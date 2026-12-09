import "../config/selected/server.txt" as server_text : Str

## Where this build may connect. Before Roc runs, the launcher copies one
## variant folder from config/ to config/selected/: config/release/ unless
## you pass --config. Both files are committed, so the grant built from
## them is reviewed with the code.
Server := [].{
	Local : [NoLocal, Local({ host : Str, port : U16 })]

	Config : { host : Str, local : Local }

	## Parsed at compile time, so a bad file fails the build, never the app.
	config : Config
	config = parse(server_text)

	## Any host on 443, and in a dev build the loopback test server too.
	endpoints : List([Exact(Str, U16), AnyHostOn(U16), AnyEndpoint])
	endpoints = endpoints_for(config.local)

	endpoints_for : Local -> List([Exact(Str, U16), AnyHostOn(U16), AnyEndpoint])
	endpoints_for = |local| match local {
		NoLocal => [AnyHostOn(443)]
		Local({ host, port }) => [AnyHostOn(443), Exact(host, port)]
	}

	parse : Str -> Config
	parse = |text| {
		var $found = []
		for line in text.split_on("\n") {
			trimmed = line.trim()
			if !trimmed.is_empty() and !trimmed.starts_with("#") {
				parts = trimmed.split_on("=")
				key = (parts.first() ?? "").trim()
				if !["host", "local"].contains(key) or parts.len() < 2 {
					crash "server.txt: expected host = ... or local = ..., found ${trimmed}"
				}
				$found = $found.append((key, Str.join_with(parts.drop_first(1), "=").trim()))
			}
		}
		host = value($found, "host")
		if host.is_empty() {
			crash "server.txt: host is missing"
		}
		{ host, local: local_of(value($found, "local")) }
	}

	## Decimal digits as a port, or 0 for anything else.
	port_of : Str -> U16
	port_of = |text| {
		digits = text.to_utf8()
		if digits.is_empty() or digits.len() > 5 or !digits.all(|d| d >= '0' and d <= '9') {
			0
		} else {
			n = digits.fold(0.U64, |acc, d| acc * 10 + (d - '0').to_u64())
			if (n > 65535) 0 else n.to_u16_wrap()
		}
	}

	value : List((Str, Str)), Str -> Str
	value = |found, key| found.find_first(|(seen, _)| seen == key).map_ok(|(_, text)| text) ?? "none"

	## `none`, or `HOST:PORT` for a loopback test server.
	local_of : Str -> Local
	local_of = |text|
		if text == "none" {
			NoLocal
		} else {
			parts = text.split_on(":")
			host = parts.first() ?? ""
			port = port_of(parts.last() ?? "")
			if parts.len() != 2 or port == 0 or !["127.0.0.1", "localhost"].contains(host) {
				crash "server.txt: local must be none or a loopback HOST:PORT, found ${text}"
			}
			Local({ host, port })
		}
}

expect Server.parse("# c\nhost = example.com\r\nlocal = none\n") == { host: "example.com", local: NoLocal }
expect Server.parse("host = a.test\nlocal = 127.0.0.1:47700").local == Local({ host: "127.0.0.1", port: 47700 })
