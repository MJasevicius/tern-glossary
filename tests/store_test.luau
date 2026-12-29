return function(M)
	local full = [[{
  "options": { "mark": "all", "tone": "warning", "max_notes_per_pane": 50 },
  "terms": [
    { "term": "PR", "aliases": ["pull request"], "case": "sensitive", "plural": false, "short": "A change up for review",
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
		{ name = "short not a string", source = '{"terms":[{"term":"PR","definition":"x","short":1}]}', err = "terms[1].short must be a string" },
		{ name = "long short still loads", source = '{"terms":[{"term":"PR","definition":"x","short":"' .. string.rep("a", 90) .. '"}]}',
			want = { mark = "first", tone = "info", max = 400, count = 1, term = "PR" } },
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
			want = 'PR|pull request|sensitive|false|A change up for review|Pull request "quoted"\nsecond line|https://example.com/pr|git|all|warning|50' },
		{ name = "round trip of an empty glossary", source = "{}", want = "nil|nil|nil|nil|nil|nil|nil|nil|first|info|400" },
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
				tostring(e.short), tostring(e.definition), tostring(e.links and e.links[1]), tostring(e.tags and e.tags[1]),
				again.options.mark, again.options.tone, tostring(again.options.max_notes_per_pane),
			}, "|")
			if got ~= tt.want then
				fail(tt.name, ("got %q, want %q"):format(got, tt.want))
			end
		end
	end

	local put_tests = {
		{ name = "adds a new term", entry = { term = "Kafka", short = "Event log", definition = "Long" },
			want = "added 2 Kafka|Event log|Long|nil|nil" },
		{ name = "updates ignoring case and keeps unset fields",
			entry = { term = "pr", short = "Review", definition = "Changed" },
			want = "updated 1 pr|Review|Changed|pull request|sensitive" },
		{ name = "update replaces given aliases",
			entry = { term = "PR", short = "Review", definition = "Changed", aliases = { "merge request" } },
			want = "updated 1 PR|Review|Changed|merge request|sensitive" },
	}
	for _, tt in put_tests do
		local g = M.parse('{"terms":[{"term":"PR","aliases":["pull request"],"case":"sensitive","definition":"Pull request"}]}')
		local result = M.put(g, tt.entry)
		local e = g.terms[#g.terms]
		local got = ("%s %d %s|%s|%s|%s|%s"):format(result, #g.terms, e.term, tostring(e.short), e.definition,
			tostring(e.aliases and e.aliases[1]), tostring(e.case))
		if got ~= tt.want then
			fail(tt.name, ("got %q, want %q"):format(got, tt.want))
		end
	end

	local footer_tests = {
		{ name = "short wins", entry = { term = "PR", short = "A change up for review", definition = "Long. More." },
			want = "A change up for review" },
		{ name = "no short takes the first sentence", entry = { term = "PR", definition = "Pull request. Reviewed before merge." },
			want = "Pull request." },
		{ name = "markdown is stripped", entry = { term = "PR", definition = "A **[pull](https://x.y)** `request` here" },
			want = "A pull request here" },
		{ name = "underscores stay", entry = { term = "x", short = "Sets max_notes_per_pane", definition = "d" },
			want = "Sets max_notes_per_pane" },
		{ name = "long text is cut at a word to the limit",
			entry = { term = "x", definition = string.rep("word ", 30) },
			want = string.rep("word ", 13) .. "word…" },
		{ name = "multibyte text is cut by characters",
			entry = { term = "x", short = string.rep("ą", 75), definition = "d" }, want = string.rep("ą", 69) .. "…" },
	}
	for _, tt in footer_tests do
		local got = M.footer(tt.entry)
		local n = utf8.len(got) or 0
		if got ~= tt.want or n > M.SHORT_MAX then
			fail(tt.name, ("got %q (%d chars), want %q"):format(got, n, tt.want))
		end
	end

	local proposal_tests = {
		{ name = "valid proposal is trimmed",
			source = '{"term":" eCPM ","short":" Revenue per 1000 impressions ","definition":" Long text. ","tags":["adtech"]}',
			want = "eCPM|Revenue per 1000 impressions|Long text.|adtech" },
		{ name = "short at the limit", source = '{"term":"x","short":"' .. string.rep("b", 70) .. '","definition":"d"}',
			want = "x|" .. string.rep("b", 70) .. "|d|nil" },
		{ name = "short over the limit", source = '{"term":"x","short":"' .. string.rep("b", 71) .. '","definition":"d"}',
			err = "short is 71 characters; the limit is 70" },
		{ name = "missing short", source = '{"term":"x","definition":"d"}', err = "short is missing" },
		{ name = "short on two lines", source = '{"term":"x","short":"a\\nb","definition":"d"}', err = "short must be one line" },
		{ name = "blank definition", source = '{"term":"x","short":"s","definition":"  "}', err = "definition must not be empty" },
		{ name = "blank term", source = '{"term":"  ","short":"s","definition":"d"}', err = "term must be one non-empty line" },
		{ name = "missing definition", source = '{"term":"x","short":"s"}', err = "definition must be a string" },
		{ name = "not JSON", source = "{", err = "invalid JSON" },
	}
	for _, tt in proposal_tests do
		local e, err = M.parse_proposal(tt.source)
		if tt.err then
			if e ~= nil or not err or not string.find(err, tt.err, 1, true) then
				fail(tt.name, ("got error %s, want one containing %q"):format(tostring(err), tt.err))
			end
		elseif not e then
			fail(tt.name, "unexpected error " .. tostring(err))
		else
			local got = ("%s|%s|%s|%s"):format(e.term, tostring(e.short), e.definition, tostring(e.tags and e.tags[1]))
			if got ~= tt.want then
				fail(tt.name, ("got %q, want %q"):format(got, tt.want))
			end
		end
	end

	local good = '{"term":"x","short":"s","definition":"d"}'
	local bad = '{"term":"x","short":"' .. string.rep("b", 71) .. '","definition":"d"}'
	local review_tests = {
		{ name = "new valid file is saved", text = good, last = nil, fixes = 0, alive = true, want = "save x" },
		{ name = "unchanged file is skipped", text = good, last = tern.sha256(good), fixes = 0, alive = true, want = "same" },
		{ name = "invalid file asks a live agent to fix it", text = bad, last = nil, fixes = 0, alive = true, want = "ask" },
		{ name = "invalid file after the fix limit fails", text = bad, last = nil, fixes = 2, alive = true, want = "fail" },
		{ name = "invalid file from a closed agent fails", text = bad, last = nil, fixes = 0, alive = false, want = "fail" },
		{ name = "valid file after failed fixes is saved", text = good, last = tern.sha256(bad), fixes = 2, alive = false,
			want = "save x" },
	}
	for _, tt in review_tests do
		local r = M.review_proposal(tt.text, tt.last, tt.fixes, tt.alive, 2)
		local got = r.kind .. (if r.entry then " " .. r.entry.term else "")
		local sha_ok = r.sha == tern.sha256(tt.text)
		local err_ok = (r.kind == "ask" or r.kind == "fail") == (r.err ~= nil)
		if got ~= tt.want or not sha_ok or not err_ok then
			fail(tt.name, ("got %s (sha ok %s, err %s), want %s"):format(got, tostring(sha_ok), tostring(r.err), tt.want))
		end
	end

	return #parse_tests + #round_tests + #put_tests + #footer_tests + #proposal_tests + #review_tests, failures
end
