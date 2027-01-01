## A value paired with a stable identity and monotonically advancing revision.
##
## Pass `Versioned(a)` values to `Tea.lazy_versioned` (or pass `id` and `rev`
## to `Tea.memo`) to skip rebuilding unchanged subtrees in `O(1)` without
## allocating a string memo key.
##
## **When to use:** Your TEA model holds large sub-state (such as lists, tables,
## or parsed documents) and you want `O(1)` memoized subtree skipping without
## allocating string memo keys on every render.
## **Where to start:** Wrap state with `Versioned.new`, update it with `replace`,
## `update`, or `take`/`commit` (to keep `rc == 1`), and render it with
## `Tea.lazy_versioned`.
Versioned(a) :: { id : U64, rev : U64, value : a }.{

	## Opaque capability returned by [take] so callers can move `value` out
	## uniquely (`rc == 1`) and [commit] a replacement with `rev` incremented.
	## It carries only `(id, rev)` and holds no reference to the value.
	Token :: { id : U64, rev : U64 }

	## Construct a versioned value with identity `id` starting at revision `0`.
	new : U64, a -> Versioned(a)
	new = |given_id, initial| Versioned.({ id: given_id, rev: 0, value: initial })

	## The stable identity of this versioned value.
	id : Versioned(a) -> U64
	id = |Versioned.({ id: value_id, .. })| value_id

	## The current revision of this versioned value.
	rev : Versioned(a) -> U64
	rev = |Versioned.({ rev: value_rev, .. })| value_rev

	## Read the stored value without advancing its revision.
	value : Versioned(a) -> a
	value = |Versioned.({ value: inner, .. })| inner

	## The `(id, rev)` cache key used by `Tea.memo` and `Tea.lazy_versioned`.
	key : Versioned(a) -> (U64, U64)
	key = |Versioned.({ id: value_id, rev: value_rev, .. })| (value_id, value_rev)

	## Replace the stored value and advance its revision by `1`.
	replace : Versioned(a), a -> Versioned(a)
	replace = |Versioned.({ id: value_id, rev: value_rev, .. }), next|
		Versioned.({ id: value_id, rev: value_rev + 1, value: next })

	## Transform the stored value and advance its revision by `1`.
	##
	## In `--opt=dev`, polymorphic closures can copy captured values. Use
	## [take] and [commit] when maintaining `rc == 1` in dev builds matters.
	update : Versioned(a), (a -> a) -> Versioned(a)
	update = |Versioned.({ id: value_id, rev: value_rev, value: current }), f|
		Versioned.({ id: value_id, rev: value_rev + 1, value: f(current) })

	## Fallibly transform the stored value, advancing its revision only on `Ok`.
	##
	## In `--opt=dev`, polymorphic closures can copy captured values. Use
	## [take] and [commit] when maintaining `rc == 1` in dev builds matters.
	update_try : Versioned(a), (a -> Try(a, err)) -> Try(Versioned(a), err)
	update_try = |Versioned.({ id: value_id, rev: value_rev, value: current }), f|
		match f(current) {
			Ok(next) => Ok(Versioned.({ id: value_id, rev: value_rev + 1, value: next }))
			Err(err) => Err(err)
		}

	## Move the stored value out alongside an opaque [Token] carrying only
	## `(id, rev)`. Because [Token] holds no reference to `value`, the returned
	## value keeps `rc == 1` in both `--opt=dev` and `--opt=speed`.
	take : Versioned(a) -> (a, Token)
	take = |Versioned.({ id: value_id, rev: value_rev, value: current })|
		(current, Token.({ id: value_id, rev: value_rev }))

	## Rewrap a value returned by [take] using its [Token], advancing `rev` by `1`.
	commit : Token, a -> Versioned(a)
	commit = |Token.({ id: value_id, rev: value_rev }), next|
		Versioned.({ id: value_id, rev: value_rev + 1, value: next })
}

## A newly constructed Versioned value starts at revision 0 and exposes its id, value, and key.
expect {
	v = Versioned.new(7, "hello")
	v.id() == 7 and v.rev() == 0 and v.value() == "hello" and v.key() == (7, 0)
}

## replace, update, and take/commit each preserve id and advance rev by 1.
expect {
	v0 = Versioned.new(4, 10.U64)
	v1 = v0.replace(20)
	v2 = v1.update(|n| n + 5)
	(current, token) = v2.take()
	v3 = Versioned.commit(token, current * 2)
	v1.id() == 4
		and v1.rev() == 1
		and v1.value() == 20
		and v2.rev() == 2
		and v2.value() == 25
		and v3.id() == 4
		and v3.rev() == 3
		and v3.value() == 50
		and v3.key() == (4, 3)
}

## Distinct Versioned ids produce distinct cache keys even at revision 0.
expect {
	a = Versioned.new(1, "one")
	b = Versioned.new(2, "two")
	a.rev() == 0 and b.rev() == 0 and a.key() != b.key()
}

## update_try advances rev on Ok and propagates Err unchanged.
expect {
	v = Versioned.new(9, 10.U64)
	ok = v.update_try(|n| Ok(n + 5))
	err = v.update_try(|_| Err(Bad))
	match (ok, err) {
		(Ok(next), Err(Bad)) => next.id() == 9 and next.rev() == 1 and next.value() == 15
		_ => Bool.False
	}
}
