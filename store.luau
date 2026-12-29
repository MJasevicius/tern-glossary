--!strict

export type Options = { mark: string, tone: string, max_notes_per_pane: number }

export type Entry = {
	term: string,
	aliases: { string }?,
	case: string?,
	plural: boolean?,
	definition: string,
	links: { string }?,
	tags: { string }?,
}

export type Glossary = { version: number, options: Options, terms: { Entry } }

local M = {}

local CASES = { smart = true, sensitive = true, insensitive = true }
local MARKS = { first = true, all = true }
local TONES = {
	accent = true, info = true, success = true, warning = true, error = true,
	pending = true, neutral = true, muted = true, user = true,
}

function M.path(home: string): string
	return home .. "/.config/tern-glossary/glossary.json"
end

function M.default_options(): Options
	return { mark = "first", tone = "info", max_notes_per_pane = 400 }
end

function M.empty(): Glossary
	return { version = 1, options = M.default_options(), terms = {} }
end

local function string_list(value: any, where: string): ({ string }?, string?)
	if value == nil then
		return nil, nil
	end
	if type(value) ~= "table" then
		return nil, where .. " must be a list of strings"
	end
	local out = {}
	for i, item in value do
		if type(item) ~= "string" then
			return nil, ("%s[%d] must be a string"):format(where, i)
		end
		table.insert(out, item)
	end
	return out, nil
end

local function parse_entry(raw: any, i: number): (Entry?, string?)
	local where = ("terms[%d]"):format(i)
	if type(raw) ~= "table" then
		return nil, where .. " must be an object"
	end
	if type(raw.term) ~= "string" or raw.term == "" then
		return nil, where .. ".term must be a non-empty string"
	end
	if type(raw.definition) ~= "string" then
		return nil, where .. ".definition must be a string"
	end
	if raw.case ~= nil and not CASES[raw.case] then
		return nil, where .. '.case must be "smart", "sensitive" or "insensitive"'
	end
	if raw.plural ~= nil and type(raw.plural) ~= "boolean" then
		return nil, where .. ".plural must be true or false"
	end
	local aliases, aerr = string_list(raw.aliases, where .. ".aliases")
	if aerr then
		return nil, aerr
	end
	local links, lerr = string_list(raw.links, where .. ".links")
	if lerr then
		return nil, lerr
	end
	local tags, terr = string_list(raw.tags, where .. ".tags")
	if terr then
		return nil, terr
	end
	return {
		term = raw.term,
		aliases = aliases,
		case = raw.case,
		plural = raw.plural,
		definition = raw.definition,
		links = links,
		tags = tags,
	}, nil
end

local function parse_options(raw: any): (Options?, string?)
	local options = M.default_options()
	if raw == nil then
		return options, nil
	end
	if type(raw) ~= "table" then
		return nil, "options must be an object"
	end
	if raw.mark ~= nil then
		if not MARKS[raw.mark] then
			return nil, 'options.mark must be "first" or "all"'
		end
		options.mark = raw.mark
	end
	if raw.tone ~= nil then
		if not TONES[raw.tone] then
			return nil, "options.tone is not a known tone"
		end
		options.tone = raw.tone
	end
	if raw.max_notes_per_pane ~= nil then
		local n = raw.max_notes_per_pane
		if type(n) ~= "number" or n < 1 or n ~= math.floor(n) then
			return nil, "options.max_notes_per_pane must be a whole number above 0"
		end
		options.max_notes_per_pane = n
	end
	return options, nil
end

function M.parse(source: string): (Glossary?, string?)
	local ok, raw = pcall(tern.json.decode, source)
	if not ok then
		return nil, "invalid JSON: " .. tostring(raw)
	end
	if type(raw) ~= "table" or raw[1] ~= nil then
		return nil, "the file must hold a JSON object"
	end
	local options, oerr = parse_options(raw.options)
	if not options then
		return nil, oerr
	end
	if raw.terms ~= nil and type(raw.terms) ~= "table" then
		return nil, "terms must be a list"
	end
	local terms = {}
	for i, item in raw.terms or {} do
		local entry, err = parse_entry(item, i)
		if not entry then
			return nil, err
		end
		table.insert(terms, entry)
	end
	return { version = 1, options = options, terms = terms }, nil
end

local function quote(s: string): string
	return tern.json.encode(s)
end

local function list(items: { string }): string
	local parts = {}
	for _, item in items do
		table.insert(parts, quote(item))
	end
	return "[" .. table.concat(parts, ", ") .. "]"
end

local function encode_entry(e: Entry): string
	local fields = { '"term": ' .. quote(e.term) }
	if e.aliases and #e.aliases > 0 then
		table.insert(fields, '"aliases": ' .. list(e.aliases))
	end
	if e.case then
		table.insert(fields, '"case": ' .. quote(e.case))
	end
	if e.plural ~= nil then
		table.insert(fields, '"plural": ' .. tostring(e.plural))
	end
	table.insert(fields, '"definition": ' .. quote(e.definition))
	if e.links and #e.links > 0 then
		table.insert(fields, '"links": ' .. list(e.links))
	end
	if e.tags and #e.tags > 0 then
		table.insert(fields, '"tags": ' .. list(e.tags))
	end
	return "    {\n      " .. table.concat(fields, ",\n      ") .. "\n    }"
end

function M.encode(g: Glossary): string
	local o = g.options
	local entries = {}
	for _, e in g.terms do
		table.insert(entries, encode_entry(e))
	end
	local terms = if #entries == 0 then "[]" else "[\n" .. table.concat(entries, ",\n") .. "\n  ]"
	return table.concat({
		"{",
		'  "version": 1,',
		("  \"options\": { \"mark\": %s, \"tone\": %s, \"max_notes_per_pane\": %d },"):format(
			quote(o.mark), quote(o.tone), o.max_notes_per_pane),
		'  "terms": ' .. terms,
		"}",
		"",
	}, "\n")
end

function M.find(g: Glossary, term: string): number?
	local key = string.lower(term)
	for i, e in g.terms do
		if string.lower(e.term) == key then
			return i
		end
	end
	return nil
end

function M.upsert(g: Glossary, term: string, definition: string): string
	local i = M.find(g, term)
	if i then
		g.terms[i].definition = definition
		return "updated"
	end
	table.insert(g.terms, { term = term, definition = definition })
	return "added"
end

return M
