import engine.EngineHost

## Binary service operands for the Windows platform after the engine's generic
## service envelope.
ServiceWire := [].{

	## An HTTP method token, excluding CONNECT, TRACE and TRACK.
	Method :: Str.{

		## Validate HTTP method token grammar and forbidden methods, preserving case.
		from_str : Str -> Try(Method, [NotAMethod(Str)])
		from_str = |spelling| {
			if !is_method(spelling) {
				return Err(NotAMethod("${Str.inspect(spelling)} is not an HTTP method: a method is one or more token characters"))
			}
			if ["CONNECT", "TRACE", "TRACK"].contains(ascii_upper(spelling)) {
				return Err(NotAMethod("the HTTP client refuses to send a ${ascii_upper(spelling)} request"))
			}
			Ok(Method.(spelling))
		}

		## Reject a lower-case spelling that would not be normalized.
		from_quote : Str -> Try(Method, [BadQuotedBytes(Str)])
		from_quote = |spelling| {
			method = Method.from_str(spelling).map_err(|NotAMethod(note)| BadQuotedBytes(note))?
			upper = ascii_upper(spelling)
			if spelling.to_utf8().any(|byte| byte >= 'a' and byte <= 'z') and !["DELETE", "GET", "HEAD", "OPTIONS", "POST", "PUT"].contains(upper) {
				Err(BadQuotedBytes("write ${Str.inspect(upper)}: only DELETE, GET, HEAD, OPTIONS, POST and PUT are upper-cased"))
			} else Ok(method)
		}

		## Recover the exact authored spelling.
		text : Method -> Str
		text = |Method.(spelling)| spelling

		## Methods are equal exactly when their retained text is equal.
		is_eq : _
	}

	## Cache policy carried by an HTTP request.
	Cache : [Default, NoStore, Reload, NoCache, ForceCache]

	## Credential policy carried by an HTTP request.
	Credentials : [SameOrigin, Include]

	## Transport failures before an HTTP response is available.
	HttpFailure : [Network(Str), Timeout, Refused]

	## An HTTP response retains its actual status and readable headers.
	Response : { status : U16, headers : List((Str, Str)), body : Str }

	## Append a little-endian 32-bit unsigned integer.
	put_u32 : List(U8), U32 -> List(U8)
	put_u32 = |bytes, value|
		bytes
			.append(value.to_u8_wrap())
			.append(value.shr_zf_wrap(8).to_u8_wrap())
			.append(value.shr_zf_wrap(16).to_u8_wrap())
			.append(value.shr_zf_wrap(24).to_u8_wrap())

	## Append a little-endian 64-bit unsigned integer.
	put_u64 : List(U8), U64 -> List(U8)
	put_u64 = |bytes, value| ServiceWire.put_u32(ServiceWire.put_u32(bytes, value.to_u32_wrap()), value.shr_zf_wrap(32).to_u32_wrap())

	## Append a little-endian 64-bit signed integer in two's complement.
	put_i64 : List(U8), I64 -> List(U8)
	put_i64 = |bytes, value| ServiceWire.put_u64(bytes, value.to_u64_wrap())

	## Prefix a UTF-8 string with its 32-bit byte length.
	put_str : List(U8), Str -> List(U8)
	put_str = |bytes, value| {
		text = value.to_utf8()
		if text.len() > 4294967295 {
			crash "contract: service text exceeds wire width"
		}
		count = text.len().to_u32_wrap()
		ServiceWire.put_u32(bytes, count).concat(text)
	}

	## Binary wire decoding error for service operands.
	WireError : [ShortOperand, ShortText, InvalidUtf8]

	## HTTP response header decoding error.
	ResponseHeadError : [ShortStatus, Wire(WireError)]

	## Format a [WireError] for a contract diagnostic.
	format_wire_error : WireError -> Str
	format_wire_error = |err| match err {
		ShortOperand => "short service operand"
		ShortText => "short service text"
		InvalidUtf8 => "invalid service UTF-8"
	}

	## Read a little-endian 32-bit unsigned integer at the byte offset.
	get_u32 : List(U8), U64 -> Try(U32, [ShortOperand])
	get_u32 = |bytes, at| match bytes.sublist({ start: at, len: 4 }) {
		[a, b, c, d] => Ok(a.to_u32() + b.to_u32().shl_wrap(8) + c.to_u32().shl_wrap(16) + d.to_u32().shl_wrap(24))
		_ => Err(ShortOperand)
	}

	## Read a little-endian 64-bit unsigned integer at the byte offset.
	get_u64 : List(U8), U64 -> Try(U64, [ShortOperand])
	get_u64 = |bytes, at| {
		low = ServiceWire.get_u32(bytes, at)?.to_u64()
		high = ServiceWire.get_u32(bytes, at + 4)?.to_u64()
		Ok(low + high.shl_wrap(32))
	}

	## Read a little-endian 64-bit signed integer at the byte offset.
	get_i64 : List(U8), U64 -> Try(I64, [ShortOperand])
	get_i64 = |bytes, at| ServiceWire.get_u64(bytes, at).map_ok(|bits| bits.to_i64_wrap())

	## Read a length-prefixed UTF-8 string and the offset after it.
	get_str : List(U8), U64 -> Try((Str, U64), WireError)
	get_str = |bytes, at| {
		count = (ServiceWire.get_u32(bytes, at) ? |_| ShortOperand).to_u64()
		start = at + 4
		if start > bytes.len() or count > bytes.len() - start {
			return Err(ShortText)
		}
		text = Str.from_utf8(bytes.sublist({ start, len: count })) ? |_| InvalidUtf8
		Ok((text, start + count))
	}

	## Shared HTTP request header operands, before the body and policy.
	request_head : { method : Str, url : Str, headers : List((Str, Str)) } -> List(U8)
	request_head = |{ method, url, headers }| {
		if headers.len() > 4294967295 {
			crash "contract: HTTP header count exceeds wire width"
		}
		count = headers.len().to_u32_wrap()
		head = ServiceWire.put_u32(ServiceWire.put_str(ServiceWire.put_str([], method), url), count)
		headers.fold(head, |bytes, (name, value)| ServiceWire.put_str(ServiceWire.put_str(bytes, name), value))
	}

	## Append the timeout and network policy bytes.
	request_policy : List(U8), { timeout : [Unlimited, Ms(U32)], cache : Cache, credentials : Credentials } -> List(U8)
	request_policy = |bytes, { timeout, cache, credentials }| {
		ms = match timeout {
			Unlimited => 0
			Ms(0) => crash "contract: a timeout of Ms(0) would be read as no timeout; write Unlimited for none"
			Ms(value) => value.min(600000)
		}
		cache_byte = match cache {
			Default => 1
			NoStore => 2
			Reload => 3
			NoCache => 4
			ForceCache => 5
		}
		credentials_byte = match credentials {
			SameOrigin => 1
			Include => 2
		}
		ServiceWire.put_u32(bytes, ms).append(cache_byte).append(credentials_byte)
	}

	## Decode an HTTP status and ordered headers, returning the body offset.
	response_head : List(U8) -> Try({ status : U16, headers : List((Str, Str)), end : U64 }, ResponseHeadError)
	response_head = |bytes| {
		low = bytes.get(0) ? |_| ShortStatus
		high = bytes.get(1) ? |_| ShortStatus
		status = low.to_u16() + high.to_u16().shl_wrap(8)
		count = (ServiceWire.get_u32(bytes, 2) ? |_| Wire(ShortOperand)).to_u64()
		var $at = 6.U64
		var $headers = []
		while $headers.len() < count {
			(name, after_name) = ServiceWire.get_str(bytes, $at) ? |err| Wire(err)
			(value, after_value) = ServiceWire.get_str(bytes, after_name) ? |err| Wire(err)
			$headers = $headers.append((name, value))
			$at = after_value
		}
		Ok({ status, headers: $headers, end: $at })
	}

	## Read an HTTP text response or transport failure.
	http_answer : EngineHost.ServiceOutcome -> Try(Response, HttpFailure)
	http_answer = |outcome| match outcome {
		Answered({ tag: 1, payload, handles: [] }) => {
			{ status, headers, end } = ServiceWire.response_head(payload) ?? crash "contract: malformed HTTP response head"
			body = Str.from_utf8(payload.drop_first(end)) ?? crash "contract: the HTTP response body is not UTF-8"
			Ok({ status, headers, body })
		}
		Answered({ tag: 2, payload, handles: [] }) => Err(Network(Str.from_utf8(payload) ?? crash "contract: HTTP network error is not UTF-8"))
		Answered({ tag: 7, payload: [], handles: [] }) => Err(Timeout)
		Refused => Err(Refused)
		_ => crash "contract: invalid HTTP service result"
	}
}

is_method : Str -> Bool
is_method = |text| !text.is_empty() and text.to_utf8().all(|byte| (byte >= 'A' and byte <= 'Z') or (byte >= 'a' and byte <= 'z') or (byte >= '0' and byte <= '9') or "!#$%&'*+-.^_`|~".to_utf8().contains(byte))

ascii_upper : Str -> Str
ascii_upper = |text| Str.from_utf8(text.to_utf8().map(|byte| if (byte >= 'a' and byte <= 'z') byte - 32 else byte)) ?? crash "ServiceWire.ascii_upper: ASCII case conversion preserves UTF-8"

## A response preserves case, repeated header names, and the body boundary.
expect {
	bytes = ServiceWire.put_str(ServiceWire.put_str(ServiceWire.put_str(ServiceWire.put_str([200, 0, 2, 0, 0, 0], "X-Item"), "a"), "X-Item"), "b")
	{ status, headers, end } = ServiceWire.response_head(bytes.append('!'))?
	{ status, headers, end } == { status: 200, headers: [("X-Item", "a"), ("X-Item", "b")], end: bytes.len() }
}

## A length extending past the response fails before the body can be read.
expect ServiceWire.response_head([200, 0, 1, 0, 0, 0, 1, 0, 0, 0]).is_err()

## 64-bit unsigned and signed integers round-trip through little-endian wire bytes.
expect {
	bytes = ServiceWire.put_i64(ServiceWire.put_u64([], 0x0102030405060708), -42)
	ServiceWire.get_u64(bytes, 0) == Ok(0x0102030405060708) and ServiceWire.get_i64(bytes, 8) == Ok(-42)
}

## HTTP methods reject forbidden and malformed spellings.
expect {
	ServiceWire.Method.from_quote("get").is_ok()
		and ServiceWire.Method.from_quote("patch").is_err()
		and ServiceWire.Method.from_str("patch").map_ok(|method| method.text()) == Ok("patch")
		and ServiceWire.Method.from_str("TRACE").is_err()
		and ServiceWire.Method.from_str("").is_err()
}
