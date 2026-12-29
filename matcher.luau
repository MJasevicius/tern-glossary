--!strict

export type Entry = {
	term: string,
	aliases: { string }?,
	case: string?,
	plural: boolean?,
	definition: string,
	links: { string }?,
	tags: { string }?,
}

export type Pattern = {
	needle: string,
	exact: boolean,
	suffixes: { string },
	entry: number,
}

export type Hit = { from: number, to: number, entry: number }

local M = {}

local function is_word_byte(b: number?): boolean
	if b == nil then
		return false
	end
	return b >= 128 or b == 95 or (b >= 48 and b <= 57) or (b >= 65 and b <= 90) or (b >= 97 and b <= 122)
end

function M.is_acronym(word: string): boolean
	return string.find(word, "%u") ~= nil and string.find(word, "%l") == nil
end

local function exact_case(word: string, mode: string?): boolean
	if mode == "sensitive" then
		return true
	end
	if mode == "insensitive" then
		return false
	end
	return M.is_acronym(word)
end

local function suffixes_for(word: string, plural: boolean?): { string }
	if plural == false or not is_word_byte(string.byte(word, -1)) then
		return { "" }
	end
	if M.is_acronym(word) then
		return { "s", "" }
	end
	return { "es", "s", "" }
end

function M.compile(entries: { Entry }): { Pattern }
	local patterns: { Pattern } = {}
	for index, entry in entries do
		local words = { entry.term }
		for _, alias in entry.aliases or {} do
			table.insert(words, alias)
		end
		for _, word in words do
			if word ~= "" then
				local exact = exact_case(word, entry.case)
				table.insert(patterns, {
					needle = if exact then word else string.lower(word),
					exact = exact,
					suffixes = suffixes_for(word, entry.plural),
					entry = index,
				})
			end
		end
	end
	table.sort(patterns, function(a, b)
		return #a.needle > #b.needle
	end)
	return patterns
end

local function blank(text: string, ranges: { { number } }): string
	if #ranges == 0 then
		return text
	end
	local parts = {}
	local pos = 1
	for _, r in ranges do
		table.insert(parts, string.sub(text, pos, r[1] - 1))
		table.insert(parts, string.rep(" ", r[2] - r[1] + 1))
		pos = r[2] + 1
	end
	table.insert(parts, string.sub(text, pos))
	return table.concat(parts)
end

local function fence_ranges(text: string): { { number } }
	local ranges = {}
	local pos, n = 1, #text
	local open_char: string? = nil
	local open_len, open_start = 0, 0
	while pos <= n do
		local nl = string.find(text, "\n", pos, true)
		local line_end = if nl then nl - 1 else n
		local line = string.sub(text, pos, line_end)
		local run = string.match(line, "^ ? ? ?(`+)") or string.match(line, "^ ? ? ?(~+)")
		if open_char == nil then
			if run and #run >= 3 then
				open_char, open_len, open_start = string.sub(run, 1, 1), #run, pos
			end
		elseif run and string.sub(run, 1, 1) == open_char and #run >= open_len
			and string.match(line, "^ ? ? ?" .. string.rep("%" .. open_char, #run) .. "%s*$") then
			table.insert(ranges, { open_start, line_end })
			open_char = nil
		end
		pos = line_end + 2
	end
	if open_char ~= nil then
		table.insert(ranges, { open_start, n })
	end
	return ranges
end

local function inline_code_ranges(text: string): { { number } }
	local ranges = {}
	local i = 1
	while true do
		local s, e = string.find(text, "`+", i)
		if not s or not e then
			break
		end
		local len = e - s + 1
		local j = e + 1
		local close: number? = nil
		while true do
			local cs, ce = string.find(text, "`+", j)
			if not cs or not ce then
				break
			end
			if ce - cs + 1 == len then
				close = ce
				break
			end
			j = ce + 1
		end
		if close then
			table.insert(ranges, { s, close })
			i = close + 1
		else
			i = e + 1
		end
	end
	return ranges
end

local function pattern_ranges(text: string, pattern: string): { { number } }
	local ranges = {}
	local i = 1
	while true do
		local s, e = string.find(text, pattern, i)
		if not s or not e then
			break
		end
		table.insert(ranges, { s, e })
		i = e + 1
	end
	return ranges
end

function M.mask(text: string): string
	local masked = blank(text, fence_ranges(text))
	masked = blank(masked, inline_code_ranges(masked))
	masked = blank(masked, pattern_ranges(masked, "%]%([^%)\n]*%)"))
	return blank(masked, pattern_ranges(masked, "%a[%w+.-]*://[^%s%)%]>]+"))
end

local function match_end(hay: string, p: Pattern, e: number): number?
	local check_right = is_word_byte(string.byte(p.needle, -1))
	for _, suffix in p.suffixes do
		local stop = e + #suffix
		if suffix == "" or string.sub(hay, e + 1, stop) == suffix then
			if not check_right or not is_word_byte(string.byte(hay, stop + 1)) then
				return stop
			end
		end
	end
	return nil
end

local function left_ok(hay: string, p: Pattern, s: number): boolean
	if not is_word_byte(string.byte(p.needle, 1)) then
		return true
	end
	return not is_word_byte(string.byte(hay, s - 1))
end

local function resolve(hits: { Hit }, first_only: boolean): { Hit }
	table.sort(hits, function(a, b)
		if a.from ~= b.from then
			return a.from < b.from
		end
		return a.to > b.to
	end)
	local kept: { Hit } = {}
	local seen: { [number]: boolean } = {}
	local last_to = -1
	for _, h in hits do
		if h.from >= last_to and not (first_only and seen[h.entry]) then
			table.insert(kept, h)
			seen[h.entry] = true
			last_to = h.to
		end
	end
	return kept
end

function M.find(patterns: { Pattern }, text: string, first_only: boolean?): { Hit }
	local masked = M.mask(text)
	local lowered = string.lower(masked)
	local hits: { Hit } = {}
	for _, p in patterns do
		local hay = if p.exact then masked else lowered
		local init = 1
		while true do
			local s, e = string.find(hay, p.needle, init, true)
			if not s or not e then
				break
			end
			local stop = if left_ok(hay, p, s) then match_end(hay, p, e) else nil
			if stop then
				table.insert(hits, { from = s - 1, to = stop, entry = p.entry })
				init = stop + 1
			else
				init = s + 1
			end
		end
	end
	return resolve(hits, first_only == true)
end

return M
