return function(M)
	local tests = {
		{ name = "acronym matches exact case", entries = { { term = "PR", definition = "" } },
			text = "Open a PR now", want = { { "PR", 7, 1 } } },
		{ name = "acronym ignores other case", entries = { { term = "PR", definition = "" } },
			text = "pr review and Pr", want = {} },
		{ name = "acronym plural", entries = { { term = "PR", definition = "" } },
			text = "two PRs merged", want = { { "PRs", 4, 1 } } },
		{ name = "acronym not inside a word", entries = { { term = "PR", definition = "" } },
			text = "PRESS SPRINT PRS", want = {} },
		{ name = "acronym takes no es plural", entries = { { term = "PR", definition = "" } },
			text = "PRes", want = {} },
		{ name = "not at the end of a longer word", entries = { { term = "van", definition = "" } },
			text = "caravan van", want = { { "van", 8, 1 } } },
		{ name = "word ignores case", entries = { { term = "Kafka", definition = "" } },
			text = "kafka and KAFKA", want = { { "kafka", 0, 1 }, { "KAFKA", 10, 1 } } },
		{ name = "word plurals", entries = { { term = "bus", definition = "" } },
			text = "two buses, one bus", want = { { "buses", 4, 1 }, { "bus", 15, 1 } } },
		{ name = "plural off", entries = { { term = "campaign", plural = false, definition = "" } },
			text = "campaigns", want = {} },
		{ name = "longer term wins at hyphen", entries = { { term = "van", definition = "" }, { term = "svc-van", definition = "" } },
			text = "svc-van vanilla van", want = { { "svc-van", 0, 2 }, { "van", 16, 1 } } },
		{ name = "fenced code skipped", entries = { { term = "Kafka", definition = "" } },
			text = "Use Kafka.\n```\nKafka here\n```\nAfter Kafka", want = { { "Kafka", 4, 1 }, { "Kafka", 36, 1 } } },
		{ name = "tilde fence skipped", entries = { { term = "Kafka", definition = "" } },
			text = "~~~\nKafka\n~~~\nKafka", want = { { "Kafka", 14, 1 } } },
		{ name = "unclosed fence runs to the end", entries = { { term = "Kafka", definition = "" } },
			text = "```go\nKafka", want = {} },
		{ name = "inline code skipped", entries = { { term = "Kafka", definition = "" } },
			text = "`Kafka` and Kafka", want = { { "Kafka", 12, 1 } } },
		{ name = "double backtick code skipped", entries = { { term = "Kafka", definition = "" } },
			text = "``a ` Kafka`` Kafka", want = { { "Kafka", 14, 1 } } },
		{ name = "link label kept, target skipped", entries = { { term = "Kafka", definition = "" } },
			text = "[Kafka](https://kafka.apache.org/Kafka)", want = { { "Kafka", 1, 1 } } },
		{ name = "bare URL skipped", entries = { { term = "Kafka", definition = "" } },
			text = "see https://x.io/Kafka/docs", want = {} },
		{ name = "aliases match", entries = { { term = "eCPM", aliases = { "effective CPM" }, definition = "" } },
			text = "the effective cpm and eCPM", want = { { "effective cpm", 4, 1 }, { "eCPM", 22, 1 } } },
		{ name = "first only", entries = { { term = "Kafka", definition = "" } }, first = true,
			text = "Kafka, Kafka", want = { { "Kafka", 0, 1 } } },
		{ name = "sensitive word", entries = { { term = "Go", case = "sensitive", definition = "" } },
			text = "go Go GO", want = { { "Go", 3, 1 } } },
		{ name = "insensitive acronym", entries = { { term = "API", case = "insensitive", definition = "" } },
			text = "api API", want = { { "api", 0, 1 }, { "API", 4, 1 } } },
		{ name = "non-ASCII letter is part of a word", entries = { { term = "van", definition = "" } },
			text = "vanė van", want = { { "van", 6, 1 } } },
		{ name = "overlap keeps the longest", entries = { { term = "ad", definition = "" }, { term = "ad request", definition = "" } },
			text = "an ad request", want = { { "ad request", 3, 2 } } },
		{ name = "empty glossary", entries = {}, text = "anything", want = {} },
	}

	local failures = {}
	for _, tt in tests do
		local hits = M.find(M.compile(tt.entries), tt.text, tt.first)
		local got = {}
		for _, h in hits do
			table.insert(got, ("%s@%d#%d"):format(string.sub(tt.text, h.from + 1, h.to), h.from, h.entry))
		end
		local want = {}
		for _, w in tt.want do
			table.insert(want, ("%s@%d#%d"):format(w[1], w[2], w[3]))
		end
		local g, w = table.concat(got, ", "), table.concat(want, ", ")
		if g ~= w then
			table.insert(failures, ("matcher: %s: got [%s], want [%s]"):format(tt.name, g, w))
		end
	end
	return #tests, failures
end
