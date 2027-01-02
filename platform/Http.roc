import Clock
import Effect
import ServiceWire

## Text HTTP requests through the Windows native networking stack.
## The app lists each allowed origin in `Grants.http`.
##
## **When to use:** You need GET/POST/PUT/DELETE HTTP requests to allowlisted
## origins via WinHTTP.
## **Where to start:** Grant the origin in `Grants.http`, then call
## `Http.http` or `Http.http_body` and execute it with `Signals.ask` or `Tea.send`.
Http := [].{

	## Cache policy carried by an HTTP request.
	Cache : ServiceWire.Cache

	## Credential policy carried by an HTTP request.
	Credentials : ServiceWire.Credentials

	## The HTTP request method, validated as an HTTP token.
	Method : ServiceWire.Method

	## Configure a text HTTP request. Method literals are checked and timeouts are per request.
	HttpProps := {
		url : Str,
		method : Method ?? "GET",
		headers : List((Str, Str)) ?? [],
		body : Str ?? "",
		timeout : [Unlimited, Ms(Clock.Milliseconds)] ?? Unlimited,
		cache : Cache ?? Default,
		credentials : Credentials ?? SameOrigin,
	}

	## An HTTP response at any status, for applications that classify statuses.
	Response : ServiceWire.Response

	## Transport failures before an HTTP response is available.
	HttpFailure : ServiceWire.HttpFailure

	## Transport failures or non-2xx status for [http_body].
	HttpError : [Network(Str), Timeout, Refused, Status(U16)]

	## Send an HTTP request and inspect any returned status.
	http : HttpProps -> Effect.Ask(Response, HttpFailure)
	http = |HttpProps.({ method, url, headers, body, timeout, cache, credentials })| {
		head = ServiceWire.request_head({ method: method.text(), url, headers })
		payload = ServiceWire.request_policy(ServiceWire.put_str(head, body), { timeout, cache, credentials })
		Effect.ask(
			{
				kind: 1,
				payload,
				handles: [],
				policy: { dispose: Keep, supersede: Cancel, keep_current: Allow, delivery: OneShotWithProgress, exclusive: 0 },
				local_refusal: None,
			},
			ServiceWire.http_answer,
		)
	}

	## Ask for a 2xx response body, treating other statuses as `Status(code)`.
	http_body : HttpProps -> Effect.Ask(Str, HttpError)
	http_body = |props| Http.http(props).map(
		|result| match result {
			Ok(response) => if (response.status >= 200 and response.status < 300) Ok(response.body) else Err(Status(response.status))
			Err(Network(reason)) => Err(Network(reason))
			Err(Timeout) => Err(Timeout)
			Err(Refused) => Err(Refused)
		},
	)
}
