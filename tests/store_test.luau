return function(M)
	local full = [[{
  "options": { "mark": "all", "tone": "warning", "max_notes_per_pane": 50 },
  "terms": [
    { "term": "PR", "aliases": ["pull request"], "case": "sensitive", "plural": false,
      "definition": "Pull request \"quoted\"\nsecond line", "links": ["https://example.com/pr"], "tags": ["git"] }
  ]
}]]

	local parse_tests = {
		{ name = "minimal file uses default options", source = '{"terms":[{"term":"PR","definition":"Pull request"}]}',
			want = { mark = "first", tone = "info", max = 400, count = 1, term = "PR" } },
		{ name = "empty object", source = "{}", want = { mark = "first", tone = "info", max = 400, count = 0 } },
		{ name = "all fields", source = full, want = { mark = "all", tone = "warning", max = 50, count = 1, term = "PR" } },
		{ name = "invalid JSON", source = "{", err = "invalid JSON" },
		{ name = "not an object", source = "[1]", err = "must hold a JSON object" },
		{ name = "terms not a list", source = '{"terms":"PR"}', err = "terms must be a list" },
		{ name = "missing definition", source = '{"terms":[{"term":"PR"}]}', err = "terms[1].definition must be a string" },
		{ name = "empty term", source = '{"terms":[{"term":"","definition":"x"}]}', err = "terms[1].term must be a non-empty string" },
		{ name = "bad case", source = '{"terms":[{"term":"PR","definition":"x","case":"upper"}]}', err = "terms[1].case" },
		{ name = "alias not a string", source = '{"terms":[{"term":"PR","definition":"x","aliases":[1]}]}', err = "terms[1].aliases[1] must be a string" },
		{ name = "bad mark option", source = '{"options":{"mark":"some"}}', err = "options.mark" },
		{ name = "bad tone option", source = '{"options":{"tone":"pink"}}', err = "options.tone" },
		{ name = "fractional note cap", source = '{"options":{"max_notes_per_pane":1.5}}', err = "options.max_notes_per_pane" },
	}

	local failures = {}
	local function fail(name: string, msg: string)
		table.insert(failures, ("store: %s: %s"):format(name, msg))
	end

	for _, tt in parse_tests do
		local g, err = M.parse(tt.source)
		if tt.err then
			if g ~= nil or not err or not string.find(err, tt.err, 1, true) then
				fail(tt.name, ("got error %s, want one containing %q"):format(tostring(err), tt.err))
			end
		elseif not g then
			fail(tt.name, "unexpected error " .. tostring(err))
		else
			local w = tt.want
			local got = ("%s %s %d %d %s"):format(g.options.mark, g.options.tone, g.options.max_notes_per_pane, #g.terms,
				tostring(g.terms[1] and g.terms[1].term))
			local want = ("%s %s %d %d %s"):format(w.mark, w.tone, w.max, w.count, tostring(w.term))
			if got ~= want then
				fail(tt.name, ("got %s, want %s"):format(got, want))
			end
		end
	end

	local round_tests = {
		{ name = "round trip keeps every field", source = full,
			want = 'PR|pull request|sensitive|false|Pull request "quoted"\nsecond line|https://example.com/pr|git|all|warning|50' },
		{ name = "round trip of an empty glossary", source = "{}", want = "nil|nil|nil|nil|nil|nil|nil|first|info|400" },
	}
	for _, tt in round_tests do
		local first = M.parse(tt.source)
		local again, err = M.parse(M.encode(first))
		if not again then
			fail(tt.name, "re-parse failed: " .. tostring(err))
		else
			local e = again.terms[1] or {}
			local got = table.concat({
				tostring(e.term), tostring(e.aliases and e.aliases[1]), tostring(e.case), tostring(e.plural),
				tostring(e.definition), tostring(e.links and e.links[1]), tostring(e.tags and e.tags[1]),
				again.options.mark, again.options.tone, tostring(again.options.max_notes_per_pane),
			}, "|")
			if got ~= tt.want then
				fail(tt.name, ("got %q, want %q"):format(got, tt.want))
			end
		end
	end

	local upsert_tests = {
		{ name = "adds a new term", term = "Kafka", def = "Event log", want = "added", count = 2, def_at = { 2, "Event log" } },
		{ name = "updates ignoring case", term = "pr", def = "Changed", want = "updated", count = 1, def_at = { 1, "Changed" } },
	}
	for _, tt in upsert_tests do
		local g = M.parse('{"terms":[{"term":"PR","definition":"Pull request"}]}')
		local result = M.upsert(g, tt.term, tt.def)
		local got = ("%s %d %s"):format(result, #g.terms, g.terms[tt.def_at[1]].definition)
		local want = ("%s %d %s"):format(tt.want, tt.count, tt.def_at[2])
		if got ~= want then
			fail(tt.name, ("got %s, want %s"):format(got, want))
		end
	end

	return #parse_tests + #round_tests + #upsert_tests, failures
end
