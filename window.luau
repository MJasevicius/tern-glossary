--!strict

local matcher = require("./matcher")
local store = require("./store")

type PaneState = {
	cols: { [string]: { sig: string, notes: { string } } },
	notes: { [string]: number },
	count: number,
}

local HOME = tern.getenv("HOME") or ""
local PATH = store.path(HOME)
local DIR = string.match(PATH, "^(.*)/[^/]*$") :: string
local INBOX = DIR .. "/inbox"
local WIDGET_ID = "glossary/term"
local CONTEXT_MAX = 6000
local PROPOSAL_MAX_BYTES = 65536
local MAX_FIXES = 2
local MAX_FILE_BYTES = 1048576
local TICK_BUDGET_S = 0.015
local RECENT_COLS = 3
local CARD_TEXT_MAX = 200

local glossary = store.empty()
local patterns = matcher.compile(glossary.terms)
local last_source: string? = nil
local last_error: string? = nil
local enabled = tern.kv.get("enabled") ~= false
local panes: { [number]: PaneState } = {}
local hovered: number? = nil
local seq = 0
local jobs: { [number]: { force: boolean, todo: { string }? } } = {}
local running = false
local card_pane: number? = nil

type Define = { path: string, sha: string?, fixes: number }

local function trim(s: string): string
	return string.match(s, "^%s*(.-)%s*$") or ""
end

local function utf8_cut(text: string, max: number): number
	local cut = math.min(max, #text)
	while cut > 0 and cut < #text do
		local b = string.byte(text, cut + 1) :: number
		if b < 128 or b >= 192 then
			break
		end
		cut -= 1
	end
	return cut
end

local function short(text: string, max: number): string
	local flat = string.gsub(text, "%s+", " ")
	if #flat <= max then
		return flat
	end
	return string.sub(flat, 1, utf8_cut(flat, max - 3)) .. "…"
end

local function chunks(text: string, size: number): { string }
	local out = {}
	local rest = string.gsub(text, "%s+", " ")
	while #rest > size do
		local cut = utf8_cut(rest, size)
		local space = string.find(string.reverse(string.sub(rest, 1, cut)), " ", 1, true)
		if space and space < size // 2 then
			cut -= space
		end
		table.insert(out, string.sub(rest, 1, cut))
		rest = string.gsub(string.sub(rest, cut + 1), "^ ", "")
	end
	if rest ~= "" then
		table.insert(out, rest)
	end
	return out
end

local function pane_state(pane: number): PaneState
	local state = panes[pane]
	if not state then
		state = { cols = {}, notes = {}, count = 0 }
		panes[pane] = state
	end
	return state
end

local function drop_col(cx: any, pane: number, state: PaneState, id: string)
	local col = state.cols[id]
	if not col then
		return
	end
	for _, note in col.notes do
		cx.session:unannotate(pane, note)
		state.notes[note] = nil
		state.count -= 1
	end
	state.cols[id] = nil
end

local function clear_pane(cx: any, pane: number)
	cx.session:unannotate(pane)
	panes[pane] = nil
end

local function clear_all(cx: any)
	for pane in panes do
		clear_pane(cx, pane)
	end
	panes = {}
end

local function load(cx: any): boolean
	local source: string? = nil
	if tern.fs.exists(PATH) then
		local ok, text = pcall(tern.fs.read, PATH, MAX_FILE_BYTES)
		if not ok then
			if last_error ~= tostring(text) then
				last_error = tostring(text)
				cx:toast("error", "Glossary file can't be read", last_error)
			end
			return false
		end
		source = text
	end
	if source == last_source then
		return false
	end
	last_source = source
	local parsed, err = if source then store.parse(source) else store.empty(), nil
	if not parsed then
		if last_error ~= err then
			last_error = err
			cx:toast("error", "Glossary file has errors", err)
		end
		return false
	end
	last_error = nil
	glossary = parsed
	patterns = matcher.compile(glossary.terms)
	hovered = nil
	return true
end

local function reply_mds(node: any, out: { { id: string, text: string } })
	if node.p and node.p.role == "omp.thinking" then
		return
	end
	if node.k == "md" and node.p and type(node.p.text) == "string" then
		table.insert(out, { id = node.id, text = node.p.text })
	end
	for _, child in node.c or {} do
		reply_mds(child, out)
	end
end

local function reply_cols(cx: any, pane: number): { string }?
	local top = cx.session:surface(pane, { depth = 1, nodes = 5000 })
	if type(top) ~= "table" or not top.main then
		return nil
	end
	local ids = {}
	for _, child in top.main.c or {} do
		if child.p and child.p.role == "omp.assistant" then
			table.insert(ids, child.id)
		end
	end
	return ids
end

local function mark_col(cx: any, pane: number, state: PaneState, id: string)
	local tree = cx.session:surface(pane, { root = id, nodes = 2000 })
	if type(tree) ~= "table" or not tree.main then
		return
	end
	local mds = {}
	reply_mds(tree.main, mds)
	local parts = {}
	for _, md in mds do
		table.insert(parts, md.id .. "\0" .. md.text)
	end
	local sig = tern.sha256(table.concat(parts, "\0"))
	local old = state.cols[id]
	if old and old.sig == sig then
		return
	end
	drop_col(cx, pane, state, id)
	local col = { sig = sig, notes = {} }
	state.cols[id] = col
	local first_only = glossary.options.mark == "first"
	for _, md in mds do
		local by_entry: { [number]: { any } } = {}
		local order = {}
		for _, hit in matcher.find(patterns, md.text, first_only) do
			if not by_entry[hit.entry] then
				by_entry[hit.entry] = {}
				table.insert(order, hit.entry)
			end
			table.insert(by_entry[hit.entry], { node = md.id, from = hit.from, to = hit.to, of = "source" })
		end
		for _, entry in order do
			local ranges = by_entry[entry]
			for start = 1, #ranges, 16 do
				if state.count >= glossary.options.max_notes_per_pane then
					return
				end
				seq += 1
				local note = "g" .. tostring(seq)
				cx.session:annotate(pane, {
					id = note,
					ranges = table.move(ranges, start, math.min(start + 15, #ranges), 1, {}),
					look = "underline",
					tone = glossary.options.tone,
					muted = true,
				})
				state.notes[note] = entry
				state.count += 1
				table.insert(col.notes, note)
			end
		end
	end
end

local function plan(cx: any, pane: number, force: boolean): { string }?
	local ids = reply_cols(cx, pane)
	if not ids then
		clear_pane(cx, pane)
		return nil
	end
	local state = pane_state(pane)
	local present = {}
	for _, id in ids do
		present[id] = true
	end
	for id in state.cols do
		if not present[id] then
			drop_col(cx, pane, state, id)
		end
	end
	local todo = {}
	for i = #ids, 1, -1 do
		local id = ids[i]
		if force or not state.cols[id] or i > #ids - RECENT_COLS then
			table.insert(todo, id)
		end
	end
	return todo
end

local function run_jobs(cx: any)
	local started = os.clock()
	for pane, job in jobs do
		local todo = job.todo
		if todo == nil then
			todo = plan(cx, pane, job.force) or {}
			job.todo = todo
		end
		while #todo > 0 do
			if os.clock() - started > TICK_BUDGET_S then
				tern.timer(0, function(next_cx)
					if next_cx then
						run_jobs(next_cx)
					end
				end)
				return
			end
			local state = pane_state(pane)
			if state.count >= glossary.options.max_notes_per_pane then
				table.clear(todo)
				break
			end
			mark_col(cx, pane, state, table.remove(todo, 1) :: string)
		end
		jobs[pane] = nil
	end
	running = false
	tern.chrome.refresh()
end

local function schedule(cx: any, pane: number, force: boolean)
	if not enabled then
		return
	end
	local job = jobs[pane]
	if job and job.todo == nil then
		job.force = job.force or force
	else
		jobs[pane] = { force = force }
	end
	if not running then
		running = true
		tern.timer(0, function(next_cx)
			if next_cx then
				run_jobs(next_cx)
			else
				running = false
			end
		end)
	end
end

local function is_agent(cx: any, pane: number): boolean
	local info = cx.session:pane(pane)
	return info ~= nil and info.kind == "agent"
end

local function scan_all(cx: any, force: boolean)
	for _, agent in cx.agents:list() do
		schedule(cx, agent.pane, force)
	end
end

local function refresh(cx: any, pane: number?)
	if load(cx) then
		clear_all(cx)
		scan_all(cx, true)
		return
	end
	if pane then
		schedule(cx, pane, false)
	end
end

local function save(cx: any): boolean
	local ok, err = pcall(function()
		tern.fs.mkdir(DIR)
		tern.fs.write(PATH, store.encode(glossary))
	end)
	if not ok then
		cx:toast("error", "Glossary file can't be saved", tostring(err))
		return false
	end
	return true
end

local function entry_card(entry: store.Entry): { any }
	local rows: { any } = {}
	local tags = if entry.tags and #entry.tags > 0 then table.concat(entry.tags, ", ") else nil
	table.insert(rows, { heading = true, text = short(entry.term, CARD_TEXT_MAX), label = tags })
	table.insert(rows, { text = store.footer(entry) })
	for _, line in chunks(store.plain(entry.definition), CARD_TEXT_MAX) do
		table.insert(rows, { text = line })
	end
	if entry.aliases and #entry.aliases > 0 then
		table.insert(rows, { label = "Also", text = short(table.concat(entry.aliases, ", "), CARD_TEXT_MAX) })
	end
	for _, link in entry.links or {} do
		local web = string.match(link, "^https?://[^/%s]+") ~= nil or string.match(link, "^file:") ~= nil
		table.insert(rows, { label = "Link", text = short(link, CARD_TEXT_MAX), href = if web then link else nil })
	end
	return rows
end

local function found_card(pane: number?): ({ any }, number)
	local state = if pane then panes[pane] else nil
	local seen: { [number]: boolean } = {}
	local entries = {}
	for _, entry in if state then state.notes else {} do
		if not seen[entry] then
			seen[entry] = true
			table.insert(entries, entry)
		end
	end
	table.sort(entries, function(a, b)
		return string.lower(glossary.terms[a].term) < string.lower(glossary.terms[b].term)
	end)
	local rows: { any } = { { heading = true, text = "Terms in this chat" } }
	for i, entry in entries do
		if i > 30 then
			break
		end
		local e = glossary.terms[entry]
		table.insert(rows, { label = short(e.term, 60), text = store.footer(e) })
	end
	if #entries == 0 then
		table.insert(rows, { text = "Hover an underlined term in an omp reply." })
	end
	return rows, #entries
end

local function card_markdown(e: store.Entry): string
	local lines = { "# " .. e.term, "", "*" .. store.footer(e) .. "*", "", e.definition }
	if e.aliases and #e.aliases > 0 then
		table.insert(lines, "")
		table.insert(lines, "**Also:** " .. table.concat(e.aliases, ", "))
	end
	if e.tags and #e.tags > 0 then
		table.insert(lines, "")
		table.insert(lines, "**Tags:** " .. table.concat(e.tags, ", "))
	end
	if e.links and #e.links > 0 then
		table.insert(lines, "")
		table.insert(lines, "**Links**")
		table.insert(lines, "")
		for _, link in e.links do
			local web = string.match(link, "^%a[%w+.-]*:") ~= nil
			table.insert(lines, "- " .. (if web then "<" .. link .. ">" else link))
		end
	end
	return table.concat(lines, "\n")
end

local function explain(cx: any, index: number, over: number?)
	local e = glossary.terms[index]
	if not e then
		return
	end
	hovered = index
	tern.chrome.refresh()
	local title = short("Glossary: " .. e.term, 80)
	local md = card_markdown(e)
	if not card_pane then
		for _, canvas in cx.canvas:list() do
			if canvas.owner == tern.plugin.id then
				card_pane = canvas.pane
			end
		end
	end
	if card_pane and cx.canvas:get(card_pane) then
		cx.canvas:set(card_pane, { title = title, md = md })
		return
	end
	local target = over or cx.session:focused()
	local pane, err = cx.canvas:open({ title = title, md = md, focus = false, how = "beside" })
	if not pane then
		cx:toast("error", "Can't open the glossary card", err)
		return
	end
	card_pane = pane
	if target then
		cx.layout:float(pane, target, "br", { size = { 0.4, 0.4 }, focus = false })
	end
end

tern.chrome.widget("term", {
	name = "Glossary",
	description = "Definition of the glossary term you last hovered",
	icon = "list",
	render = function(pane)
		if not enabled then
			return { text = "Glossary off", tone = "muted", command = "plugin.glossary.toggle" }
		end
		local entry = if hovered then glossary.terms[hovered] else nil
		if entry then
			return {
				text = short(entry.term, 30) .. " — " .. store.footer(entry),
				tone = "accent",
				command = "plugin.glossary.explain",
				card = entry_card(entry),
			}
		end
		local rows, count = found_card(if pane then pane.pane else nil)
		return {
			text = if count > 0 then ("Glossary · %d"):format(count) else "Glossary",
			tone = "muted",
			command = "plugin.glossary.search",
			card = rows,
		}
	end,
})

local function save_entry(cx: any, entry: store.Entry): boolean
	load(cx)
	if last_error then
		cx:toast("error", "Not saved: fix the glossary file first", last_error)
		return false
	end
	local result = store.put(glossary, entry)
	if not save(cx) then
		return false
	end
	cx:toast("success", (if result == "added" then "Added " else "Updated ") .. entry.term, store.footer(entry))
	refresh(cx, nil)
	return true
end

local function ask_long(cx: any, term: string, short_text: string, old: store.Entry?)
	cx:prompt({
		value = if old then old.definition else "",
		placeholder = "Longer description of " .. term .. " (empty: same as the short line)",
		icon = "mark",
		action = "save",
	}):next(function(long, _err, next_cx)
		if not next_cx or not long then
			return
		end
		local text = trim(long)
		save_entry(next_cx, { term = term, short = short_text, definition = if text == "" then short_text else text })
	end)
end

local function ask_short(cx: any, term: string, value: string)
	local index = store.find(glossary, term)
	local old = if index then glossary.terms[index] else nil
	cx:prompt({
		value = value,
		placeholder = ("Short line for the footer, at most %d characters"):format(store.SHORT_MAX),
		icon = "mark",
		action = "next",
	}):next(function(short_text, _err, next_cx)
		if not next_cx or not short_text then
			return
		end
		local text = trim(short_text)
		local err = store.check_short(text)
		if err then
			next_cx:toast("warning", "Shorten the line", err)
			ask_short(next_cx, term, text)
			return
		end
		ask_long(next_cx, term, text, old)
	end)
end

local function selected_term(sel: any): string?
	local text = if sel then trim(sel.text) else ""
	if text == "" or #text > 80 or string.find(text, "\n", 1, true) then
		return nil
	end
	return text
end

local function ask_term(cx: any, seed: string, next_step: (any, string) -> ())
	cx:prompt({ value = seed, placeholder = "Term or acronym", icon = "mark", action = "next" })
		:next(function(term, _err, next_cx)
			if not next_cx or not term then
				return
			end
			local clean = trim(term)
			if clean ~= "" then
				next_step(next_cx, clean)
			end
		end)
end

tern.command({
	id = "add",
	title = "Glossary: Add or update term by hand…",
	description = "Starts from the selected text when there is one",
	icon = "mark",
	run = function(cx)
		load(cx)
		ask_term(cx, selected_term(cx.session:selection(nil, { max_chars = 200 })) or "", function(next_cx, term)
			local index = store.find(glossary, term)
			ask_short(next_cx, term, if index then store.footer(glossary.terms[index]) else "")
		end)
	end,
})

local function defines(): { [string]: Define }
	return tern.kv.get("defines") or {}
end

local function set_define(pane: number, job: Define?)
	local all = defines()
	all[tostring(pane)] = job
	tern.kv.set("defines", all)
end

local function selection_context(cx: any, sel: any): string?
	local range = if sel and sel.source then sel.source.ranges[1] else nil
	if not range then
		return nil
	end
	local tree = cx.session:surface(sel.pane, { root = range.message or range.node, nodes = 2000 })
	local mds = {}
	if type(tree) == "table" and tree.main then
		reply_mds(tree.main, mds)
	end
	local at = 0
	for i, md in mds do
		if md.id == range.node then
			at = i
		end
	end
	if at == 0 then
		return short(range.text, CONTEXT_MAX)
	end
	local lo, hi, size = at, at, #mds[at].text
	while true do
		local grew = false
		if hi < #mds and size + #mds[hi + 1].text <= CONTEXT_MAX then
			hi += 1
			size += #mds[hi].text
			grew = true
		end
		if lo > 1 and size + #mds[lo - 1].text <= CONTEXT_MAX then
			lo -= 1
			size += #mds[lo].text
			grew = true
		end
		if not grew then
			break
		end
	end
	local parts = {}
	for i = lo, hi do
		table.insert(parts, mds[i].text)
	end
	local joined = table.concat(parts, "\n\n")
	return string.sub(joined, 1, utf8_cut(joined, CONTEXT_MAX))
end

local function define_prompt(term: string, context: string?, cwd: string, path: string, old: store.Entry?): string
	local lines = {
		"Help me add a term to my personal glossary (the Tern glossary plugin).",
		"",
		"Term: " .. term,
	}
	if old then
		table.insert(lines, "")
		table.insert(lines, "It is already in the glossary. Improve this entry rather than starting over:")
		table.insert(lines, "```json")
		table.insert(lines, store.encode_entry(old))
		table.insert(lines, "```")
	end
	if context then
		table.insert(lines, "")
		table.insert(lines, "Where I saw it, in an omp reply about " .. cwd .. ":")
		table.insert(lines, "<excerpt>")
		table.insert(lines, context)
		table.insert(lines, "</excerpt>")
	end
	for _, line in {
		"",
		"Work out what the term means here. Look at the code or docs in this directory when that helps. Keep it brief: no long investigation.",
		"Define the term in general, the way it is used in this work. The excerpt only shows where I met it: do not describe that one case.",
		"",
		"Then write this JSON object to " .. path .. " (create the folder if needed):",
		"```json",
		"{",
		'  "term": "the usual spelling, singular",',
		'  "aliases": ["other spellings or the expanded form"],',
		('  "short": "one plain line, at most %d characters, no Markdown, not repeating the term",'):format(store.SHORT_MAX),
		'  "definition": "Markdown, 2 to 5 short sentences: what it is, where it shows up here, an example if it helps",',
		'  "tags": ["a topic or two"],',
		'  "links": ["URLs or file paths worth opening"]',
		"}",
		"```",
		"Leave out aliases, tags or links you have nothing for.",
		"",
		"When your turn ends, the plugin saves that file into the glossary. Then show me the short line and the definition.",
		"If I ask for changes, write the whole file again.",
	} do
		table.insert(lines, line)
	end
	return table.concat(lines, "\n")
end

local function start_define(cx: any, term: string, sel: any)
	load(cx)
	local source = if sel then sel.pane else cx.session:focused()
	local info = if source then cx.session:pane(source) else nil
	local cwd = if info and info.cwd then info.cwd else HOME
	local index = store.find(glossary, term)
	seq += 1
	local path = ("%s/%d-%d.json"):format(INBOX, os.time(), seq)
	local prompt = define_prompt(term, selection_context(cx, sel), cwd, path,
		if index then glossary.terms[index] else nil)
	local ok, pane = pcall(function()
		return cx.agents:start({ prompt = prompt, cwd = cwd, how = "tab" })
	end)
	if not ok then
		cx:toast("error", "Can't start the agent", tostring(pane))
		return
	end
	set_define(pane, { path = path, fixes = 0 })
end

local function import_define(cx: any, pane: number, alive: boolean)
	local job = defines()[tostring(pane)]
	if not job or not tern.fs.exists(job.path) then
		return
	end
	local ok, text = pcall(tern.fs.read, job.path, PROPOSAL_MAX_BYTES)
	if not ok then
		cx:toast("error", "Can't read the agent's glossary entry", tostring(text))
		return
	end
	local review = store.review_proposal(text, job.sha, job.fixes, alive, MAX_FIXES)
	if review.kind == "same" then
		return
	end
	if review.kind == "ask" then
		job.fixes += 1
		job.sha = review.sha
		set_define(pane, job)
		cx.agents:ask(pane, ("The glossary plugin could not save %s: %s. Fix it and write the whole file again.")
			:format(job.path, review.err :: string))
		return
	end
	if review.kind == "fail" then
		job.sha = review.sha
		set_define(pane, job)
		cx:toast("error", "The agent's glossary entry was not saved", review.err)
		return
	end
	if save_entry(cx, review.entry :: store.Entry) then
		job.sha = review.sha
		job.fixes = 0
		set_define(pane, job)
	end
end

local function finish_define(cx: any, pane: number)
	local job = defines()[tostring(pane)]
	if not job then
		return
	end
	import_define(cx, pane, false)
	pcall(tern.fs.remove, job.path)
	set_define(pane, nil)
end

tern.command({
	id = "define",
	title = "Glossary: Define selected term with omp",
	description = "Opens omp in a new tab to write the short line and the description from the reply around it",
	icon = "sparkle",
	keys = { "ctrl+alt+cmd+g" },
	run = function(cx)
		local sel = cx.session:selection(nil, { max_chars = 400 })
		local term = selected_term(sel)
		if term then
			local ok, err = xpcall(start_define, debug.traceback, cx, term, sel)
			if not ok then
				tern.log.error("glossary define failed", err)
				cx:toast("error", "Glossary: define failed", tostring(err))
			end
			return
		end
		ask_term(cx, "", function(next_cx, typed)
			start_define(next_cx, typed, sel)
		end)
	end,
})

tern.command({
	id = "edit",
	title = "Glossary: Edit glossary file",
	icon = "file",
	run = function(cx)
		if not tern.fs.exists(PATH) and not save(cx) then
			return
		end
		cx:open(PATH, "beside")
	end,
})

tern.command({
	id = "search",
	title = "Glossary: Look up term…",
	icon = "search",
	run = function(cx)
		load(cx)
		if #glossary.terms == 0 then
			cx:toast("info", "The glossary is empty", "Add a term with Glossary: Add or update term…")
			return
		end
		local items = {}
		for i, e in glossary.terms do
			table.insert(items, { label = e.term, detail = store.footer(e), index = i })
		end
		table.sort(items, function(a, b)
			return string.lower(a.label) < string.lower(b.label)
		end)
		cx:pick({ items = items, placeholder = "Look up a term", icon = "search", action = "show" })
			:next(function(item, _err, next_cx)
				if item and next_cx then
					explain(next_cx, item.index, nil)
				end
			end)
	end,
})

tern.command({
	id = "explain",
	title = "Glossary: Explain last hovered term",
	icon = "list",
	run = function(cx)
		if hovered and glossary.terms[hovered] then
			explain(cx, hovered, nil)
		else
			cx:action("plugin.glossary.search")
		end
	end,
})

tern.command({
	id = "rescan",
	title = "Glossary: Reload and mark again",
	icon = "refresh",
	run = function(cx)
		load(cx)
		clear_all(cx)
		scan_all(cx, true)
	end,
})

tern.command({
	id = "toggle",
	title = "Glossary: Turn marks on or off",
	icon = "eye",
	run = function(cx)
		enabled = not enabled
		tern.kv.set("enabled", enabled)
		if enabled then
			scan_all(cx, true)
		else
			clear_all(cx)
			table.clear(jobs)
		end
		tern.chrome.refresh()
		cx:toast("info", if enabled then "Glossary marks on" else "Glossary marks off")
	end,
})

tern.command({
	id = "widget",
	title = "Glossary: Add widget to the widget bar",
	icon = "sliders",
	run = function(cx)
		local widgets = cx.settings:get("widgets") or {}
		for _, w in widgets do
			if type(w) == "table" and w.id == WIDGET_ID then
				cx:toast("info", "The Glossary widget is already in the widget bar")
				return
			end
		end
		local updated = table.clone(widgets)
		table.insert(updated, { id = WIDGET_ID })
		cx.settings:set("widgets", updated)
		cx:toast("success", "Added the Glossary widget", "Move or remove it with Edit widgets…")
	end,
})

tern.timer(0, function(cx)
	if cx then
		load(cx)
		scan_all(cx, false)
	end
end)

tern.on("window_start", function(cx)
	load(cx)
	scan_all(cx, false)
	local alive = {}
	for _, agent in cx.agents:list() do
		alive[tostring(agent.pane)] = true
	end
	for key in defines() do
		local pane = tonumber(key)
		if pane and not alive[key] then
			finish_define(cx, pane)
		end
	end
	if not tern.kv.get("widget_hint_shown") then
		tern.kv.set("widget_hint_shown", true)
		cx:toast("info", "Glossary is ready", "Add its widget: palette › Glossary: Add widget to the widget bar")
	end
end)

tern.on("agent_finished", function(ev, cx)
	if ev.result == "done" or ev.result == "failed" then
		import_define(cx, ev.pane, true)
		refresh(cx, ev.pane)
	else
		finish_define(cx, ev.pane)
	end
end)

tern.on("agent_state", function(ev, cx)
	if ev.new == "idle" or ev.new == "waiting_input" then
		refresh(cx, ev.pane)
	end
end)

tern.on("focus", function(ev, cx)
	if is_agent(cx, ev.pane) then
		refresh(cx, ev.pane)
	end
	tern.chrome.refresh()
end)

tern.on("pane_closed", function(ev, cx)
	finish_define(cx, ev.pane)
	panes[ev.pane] = nil
	jobs[ev.pane] = nil
	if ev.pane == card_pane then
		card_pane = nil
	end
end)

tern.on("annotation", function(ev, cx)
	local state = panes[ev.pane]
	local entry = if state then state.notes[ev.id] else nil
	if not entry then
		return false
	end
	if ev.act == "enter" and hovered ~= entry then
		hovered = entry
		tern.chrome.refresh()
	elseif ev.act == "click" then
		explain(cx, entry, ev.pane)
	end
	return true
end)
