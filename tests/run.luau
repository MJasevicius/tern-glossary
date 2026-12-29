local root, nonce = ...

local function chunk(path: string)
	local fn, err = loadstring(tern.fs.read(root .. "/" .. path), path)
	if not fn then
		error(err)
	end
	return fn
end

local suites = {
	{ module = "matcher.luau", test = "tests/matcher_test.luau" },
	{ module = "store.luau", test = "tests/store_test.luau" },
}

local total, failures = 0, {}
for _, s in suites do
	local ok, count, fails = pcall(function()
		return chunk(s.test)()(chunk(s.module)())
	end)
	if not ok then
		table.insert(failures, s.test .. ": " .. tostring(count))
	else
		total += count
		for _, f in fails do
			table.insert(failures, f)
		end
	end
end

local lines = { nonce, ("%s: %d cases, %d failed"):format(if #failures == 0 then "PASS" else "FAIL", total, #failures) }
for _, f in failures do
	table.insert(lines, "  " .. f)
end
return table.concat(lines, "\n")
