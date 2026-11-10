// MCP_Test — in-4D self-test of the full gate chain via MCP_Handler.handle().
//
// Exercises every action (happy path) plus the error taxonomy WITHOUT needing
// HTTP, by calling the pure handle($token; $body) seam. Runnable headless with
// tool4d (see the MCP_RunHeadlessTests method). The curl script covers the
// real wire/HTTP path; this covers routing, gating and ORDA behaviour.

shared singleton Class constructor()

// seedFixtures: idempotent. 3 Customers, 3 Orders.
Function seedFixtures()
	if (ds.Customer.all().length=0)
		This._newCustomer("Acme Co"; "a@acme.test"; True)
		This._newCustomer("Globex"; "g@globex.test"; True)
		This._newCustomer("Initech"; "i@initech.test"; False)
	end if
	if (ds.Order.all().length=0)
		var $acme : Object
		$acme:=ds.Customer.query("name = :1"; "Acme Co").first()
		var $globex : Object
		$globex:=ds.Customer.query("name = :1"; "Globex").first()
		var $acmeID : Integer
		$acmeID:=Num($acme.ID)
		This._newOrder($acmeID; 100; "open")
		This._newOrder($acmeID; 250; "shipped")
		This._newOrder(Num($globex.ID); 0; "open")
	end if

Function _newCustomer($name : Text; $email : Text; $active : Boolean)
	var $e : Object
	$e:=ds.Customer.new()
	$e.name:=$name
	$e.email:=$email
	$e.active:=$active
	$e.save()

Function _newOrder($customerID : Integer; $total : Real; $status : Text)
	var $e : Object
	$e:=ds.Order.new()
	$e.customerID:=$customerID
	$e.total:=$total
	$e.status:=$status
	$e.save()

// runAll: returns { total, passed, failed, cases:[{name,pass,detail}] }.
Function runAll() : Object
	This.seedFixtures()
	var $r : Object
	$r:=New object("cases"; New collection)

	var $FULL : Text
	$FULL:="SECRET_FULL"
	var $RO : Text
	$RO:="SECRET_RO"

	var $acmeID : Integer
	$acmeID:=Num(ds.Customer.query("name = :1"; "Acme Co").first().ID)

	var $res : Object

	// 1. schema digest (full) -> both dataclasses
	$res:=This._call($FULL; "get_schema_digest"; New object)
	This._ok($r; "schema_digest_full_200"; ($res.status=200) && ($res.env.ok=True))
	This._ok($r; "schema_digest_full_2_dataclasses"; ($res.env.data.dataclasses.length=2))
	This._ok($r; "schema_digest_host_structure"; ($res.env.data.host.structure=File(Structure file(*); fk platform path).name))

	// 2. schema digest (ro) -> Customer only
	$res:=This._call($RO; "get_schema_digest"; New object)
	This._ok($r; "schema_digest_ro_1_dataclass"; ($res.env.data.dataclasses.length=1))
	This._ok($r; "schema_digest_ro_is_customer"; ($res.env.data.dataclasses[0].name="Customer"))
	This._ok($r; "schema_digest_customer_pk"; ($res.env.data.dataclasses[0].primaryKey="ID"))

	// 3. query Customer (full)
	$res:=This._call($FULL; "query_entities"; New object("dataclass"; "Customer"))
	This._ok($r; "query_customer_200"; ($res.status=200) && ($res.env.ok=True))
	This._ok($r; "query_customer_meta_limit80"; ($res.env.meta.limit=80))
	This._ok($r; "query_customer_total3"; ($res.env.meta.total=3))

	// 4. query Order with ro token -> CAP_DENIED
	$res:=This._call($RO; "query_entities"; New object("dataclass"; "Order"))
	This._ok($r; "query_order_ro_capdenied"; ($res.status=403) && ($res.env.error.code="CAP_DENIED"))

	// 5. query with placeholder params
	$res:=This._call($FULL; "query_entities"; New object("dataclass"; "Customer"; \
		"filter"; "name = :1"; "params"; New collection("Acme Co")))
	This._ok($r; "query_filter_bind_count1"; ($res.env.meta.total=1) && ($res.env.data[0].name="Acme Co"))

	// 6. limit clamp
	$res:=This._call($FULL; "query_entities"; New object("dataclass"; "Customer"; "limit"; 500))
	This._ok($r; "query_limit_clamped"; ($res.env.meta.clamped=True) && ($res.env.meta.limit=80))

	// 7. get_entity happy
	$res:=This._call($FULL; "get_entity"; New object("dataclass"; "Customer"; "key"; $acmeID))
	This._ok($r; "get_entity_200"; ($res.status=200) && ($res.env.data.name="Acme Co"))

	// 8. get_entity NOT_FOUND
	$res:=This._call($FULL; "get_entity"; New object("dataclass"; "Customer"; "key"; 999999))
	This._ok($r; "get_entity_not_found"; ($res.status=404) && ($res.env.error.code="NOT_FOUND"))

	// 9. create_entity Order happy
	$res:=This._call($FULL; "create_entity"; New object("dataclass"; "Order"; \
		"values"; New object("customerID"; $acmeID; "total"; 42; "status"; "new")))
	This._ok($r; "create_order_200"; ($res.status=200) && ($res.env.data.created=True) && ($res.env.data.key#Null))
	var $newKey : Integer
	$newKey:=Num($res.env.data.key)

	// 10. create Customer with full token -> CAP_DENIED (write is Order-only)
	$res:=This._call($FULL; "create_entity"; New object("dataclass"; "Customer"; \
		"values"; New object("name"; "Nope")))
	This._ok($r; "create_customer_capdenied"; ($res.status=403) && ($res.env.error.code="CAP_DENIED"))

	// 11. update Order happy
	$res:=This._call($FULL; "update_entity"; New object("dataclass"; "Order"; \
		"key"; $newKey; "values"; New object("total"; 999)))
	This._ok($r; "update_order_200"; ($res.status=200) && ($res.env.data.updated=True))
	$res:=This._call($FULL; "get_entity"; New object("dataclass"; "Order"; "key"; $newKey))
	This._ok($r; "update_order_persisted"; (Num($res.env.data.total)=999))

	// 12. update NOT_FOUND
	$res:=This._call($FULL; "update_entity"; New object("dataclass"; "Order"; \
		"key"; 999999; "values"; New object("total"; 1)))
	This._ok($r; "update_order_not_found"; ($res.status=404) && ($res.env.error.code="NOT_FOUND"))

	// 13. delete Order happy
	$res:=This._call($FULL; "delete_entity"; New object("dataclass"; "Order"; "key"; $newKey))
	This._ok($r; "delete_order_200"; ($res.status=200) && ($res.env.data.deleted=True))
	$res:=This._call($FULL; "get_entity"; New object("dataclass"; "Order"; "key"; $newKey))
	This._ok($r; "delete_order_gone"; ($res.status=404))

	// 14. delete NOT_FOUND
	$res:=This._call($FULL; "delete_entity"; New object("dataclass"; "Order"; "key"; 999999))
	This._ok($r; "delete_order_not_found"; ($res.status=404) && ($res.env.error.code="NOT_FOUND"))

	// 15. call_method ping — args are POSITIONAL (collection)
	$res:=This._call($FULL; "call_method"; New object("name"; "ping"; "args"; New collection("hello")))
	This._ok($r; "call_ping_200"; ($res.status=200) && ($res.env.data.result.pong=True) && ($res.env.data.name="ping"))
	This._ok($r; "call_ping_echo_positional"; ($res.env.data.result.echo="hello"))

	// 16. call_method order_count
	$res:=This._call($FULL; "call_method"; New object("name"; "order_count"))
	This._ok($r; "call_order_count_200"; ($res.status=200) && (Value type($res.env.data.result.count)=Is real))

	// 17. call_method unknown action -> CAP_DENIED
	$res:=This._call($FULL; "call_method"; New object("name"; "no_such_action"))
	This._ok($r; "call_unknown_capdenied"; ($res.status=403) && ($res.env.error.code="CAP_DENIED"))

	// 18. call_method is NOT gated per token. A read-only token calls a
	// whitelisted action exactly like the full one — ALLOW_CALL_METHOD and
	// METHOD_WHITELIST are the only gates, and they bind every bearer alike.
	$res:=This._call($RO; "call_method"; New object("name"; "ping"))
	This._ok($r; "call_ping_ro_allowed"; ($res.status=200) && ($res.env.data.result.pong=True))

	// 19. AUTH_DENIED — no token, and bad token
	$res:=New object("status"; 0; "env"; Null)
	$res:=cs.MCP_Handler.me.handle(""; New object("v"; 1; "action"; "get_schema_digest"; "params"; New object))
	This._ok($r; "auth_missing_401"; ($res.status=401) && ($res.env.error.code="AUTH_DENIED"))
	$res:=cs.MCP_Handler.me.handle("bad_token"; New object("v"; 1; "action"; "get_schema_digest"; "params"; New object))
	This._ok($r; "auth_bad_401"; ($res.status=401) && ($res.env.error.code="AUTH_DENIED"))

	// 20. BAD_VERSION
	$res:=cs.MCP_Handler.me.handle($FULL; New object("v"; 2; "action"; "get_schema_digest"; "params"; New object))
	This._ok($r; "bad_version_400"; ($res.status=400) && ($res.env.error.code="BAD_VERSION"))

	// 21. UNKNOWN_ACTION
	$res:=This._call($FULL; "frobnicate"; New object)
	This._ok($r; "unknown_action_400"; ($res.status=400) && ($res.env.error.code="UNKNOWN_ACTION"))

	// 22. BAD_PARAMS — query without dataclass
	$res:=This._call($FULL; "query_entities"; New object)
	This._ok($r; "bad_params_400"; ($res.status=400) && ($res.env.error.code="BAD_PARAMS"))

	// 23. config verb gates — patch the host config between calls (the loader
	// reads on demand, so each patch is live immediately), restore afterwards.
	// Gate 5 runs before execute, so delete-with-bogus-key must be CAP_DENIED,
	// not NOT_FOUND. All checks use $FULL: the token allows everything, so any
	// denial can only come from the config gate.
	var $cfgFile : 4D.File
	$cfgFile:=Folder(fk database folder; *).file("Project/Sources/4D-mcp-config.pref")
	var $cfgOrig : Text
	$cfgOrig:=$cfgFile.getText()

	This._patchConfig($cfgFile; $cfgOrig; "ENABLED"; False)
	$res:=This._call($FULL; "query_entities"; New object("dataclass"; "Customer"))
	This._ok($r; "config_disabled_capdenied"; ($res.status=403) && ($res.env.error.code="CAP_DENIED"))

	This._patchConfig($cfgFile; $cfgOrig; "ALLOW_READ"; False)
	$res:=This._call($FULL; "query_entities"; New object("dataclass"; "Customer"))
	This._ok($r; "config_read_off_capdenied"; ($res.status=403) && ($res.env.error.code="CAP_DENIED"))

	This._patchConfig($cfgFile; $cfgOrig; "ALLOW_WRITE"; False)
	$res:=This._call($FULL; "create_entity"; New object("dataclass"; "Order"; \
		"values"; New object("customerID"; $acmeID; "total"; 1; "status"; "new")))
	This._ok($r; "config_write_off_capdenied"; ($res.status=403) && ($res.env.error.code="CAP_DENIED"))

	This._patchConfig($cfgFile; $cfgOrig; "ALLOW_DELETE"; False)
	$res:=This._call($FULL; "delete_entity"; New object("dataclass"; "Order"; "key"; 999999))
	This._ok($r; "config_delete_off_capdenied"; ($res.status=403) && ($res.env.error.code="CAP_DENIED"))

	This._patchConfig($cfgFile; $cfgOrig; "ALLOW_CALL_METHOD"; False)
	$res:=This._call($FULL; "call_method"; New object("name"; "ping"))
	This._ok($r; "config_call_off_capdenied"; ($res.status=403) && ($res.env.error.code="CAP_DENIED"))

	This._patchConfig($cfgFile; $cfgOrig; "METHOD_WHITELIST"; \
		New object("order_count"; New object("method"; "MCP_Fixture_OrderCount")))
	$res:=This._call($FULL; "call_method"; New object("name"; "ping"))
	This._ok($r; "config_whitelist_subset_capdenied"; ($res.status=403) && ($res.env.error.code="CAP_DENIED"))

	$cfgFile.setText($cfgOrig)
	$res:=This._call($FULL; "query_entities"; New object("dataclass"; "Customer"))
	This._ok($r; "config_restored_200"; ($res.status=200) && ($res.env.ok=True))

	// 23b. table/field exposure + wildcard grants. Fixtures: table Secret and
	// field Customer.internalNote are hide_in_REST in the catalog. The pristine
	// config has RESPECT_4D_SCHEMA=true and empty white/blacklists.
	var $STAR : Text
	$STAR:="SECRET_STAR"
	var $custDigest : Object

	// wildcard digest = exposed set only: Customer + Order, never Secret;
	// Customer's unexposed field is omitted (ID, name, email, active = 4).
	$res:=This._call($STAR; "get_schema_digest"; New object)
	This._ok($r; "star_digest_exposed_only"; ($res.env.data.dataclasses.length=2))
	$custDigest:=$res.env.data.dataclasses.query("name = :1"; "Customer")[0]
	This._ok($r; "star_digest_unexposed_field_hidden"; ($custDigest#Null) && ($custDigest.fields.length=4))

	// unexposed table is CAP_DENIED even for a wildcard token
	$res:=This._call($STAR; "query_entities"; New object("dataclass"; "Secret"))
	This._ok($r; "unexposed_table_capdenied"; ($res.status=403) && ($res.env.error.code="CAP_DENIED"))

	// unexposed field cannot be written through the API
	$res:=This._call($STAR; "update_entity"; New object("dataclass"; "Customer"; \
		"key"; $acmeID; "values"; New object("internalNote"; "x")))
	This._ok($r; "unexposed_field_write_capdenied"; ($res.status=403) && ($res.env.error.code="CAP_DENIED"))

	// unexposed field never appears in results — seeded directly via ORDA,
	// absent from both the default projection and an explicit request.
	var $eAcme : 4D.Entity
	$eAcme:=ds.Customer.query("name = :1"; "Acme Co").first()
	$eAcme.internalNote:="hush"
	$eAcme.save()
	$res:=This._call($STAR; "query_entities"; New object("dataclass"; "Customer"; \
		"filter"; "name = :1"; "params"; New collection("Acme Co")))
	This._ok($r; "unexposed_field_absent_default"; ($res.env.data[0].internalNote=Null) && ($res.env.data[0].name="Acme Co"))
	$res:=This._call($STAR; "query_entities"; New object("dataclass"; "Customer"; \
		"attributes"; New collection("name"; "internalNote")))
	This._ok($r; "unexposed_field_dropped_explicit"; ($res.env.data[0].internalNote=Null) && ($res.env.data[0].name#Null))

	// wildcard write works on an exposed table (create + delete round trip)
	$res:=This._call($STAR; "create_entity"; New object("dataclass"; "Order"; \
		"values"; New object("customerID"; $acmeID; "total"; 7; "status"; "star")))
	This._ok($r; "star_create_200"; ($res.status=200) && ($res.env.data.created=True))
	$res:=This._call($STAR; "delete_entity"; New object("dataclass"; "Order"; "key"; $res.env.data.key))
	This._ok($r; "star_delete_200"; ($res.status=200) && ($res.env.data.deleted=True))

	// RESPECT_4D_SCHEMA=false exposes everything: Secret appears, field visible
	This._patchConfig($cfgFile; $cfgOrig; "RESPECT_4D_SCHEMA"; False)
	$res:=This._call($STAR; "get_schema_digest"; New object)
	This._ok($r; "respect_off_star_sees_all"; ($res.env.data.dataclasses.length=3))
	$custDigest:=$res.env.data.dataclasses.query("name = :1"; "Customer")[0]
	This._ok($r; "respect_off_field_visible"; ($custDigest#Null) && ($custDigest.fields.length=5))

	// BLACKLIST_TABLES hides a table from digest, queries, and relations
	This._patchConfig($cfgFile; $cfgOrig; "BLACKLIST_TABLES"; New collection("Order"))
	$res:=This._call($STAR; "get_schema_digest"; New object)
	This._ok($r; "blacklist_digest_customer_only"; ($res.env.data.dataclasses.length=1) && ($res.env.data.dataclasses[0].name="Customer"))
	This._ok($r; "blacklist_relation_hidden"; ($res.env.data.dataclasses[0].relations.length=0))
	$res:=This._call($STAR; "query_entities"; New object("dataclass"; "Order"))
	This._ok($r; "blacklist_query_capdenied"; ($res.status=403) && ($res.env.error.code="CAP_DENIED"))

	// WHITELIST_TABLES overrides blacklist AND respect: Secret exposed by
	// whitelist despite hide_in_REST; Order denied even for a token listing it.
	This._patchConfig($cfgFile; $cfgOrig; "WHITELIST_TABLES"; New collection("Customer"; "Secret"))
	$res:=This._call($STAR; "get_schema_digest"; New object)
	This._ok($r; "whitelist_digest_2"; ($res.env.data.dataclasses.length=2))
	$res:=This._call($STAR; "query_entities"; New object("dataclass"; "Secret"))
	This._ok($r; "whitelist_overrides_respect"; ($res.status=200) && ($res.env.ok=True))
	$res:=This._call($FULL; "query_entities"; New object("dataclass"; "Order"))
	This._ok($r; "whitelist_bounds_list_token"; ($res.status=403) && ($res.env.error.code="CAP_DENIED"))

	$cfgFile.setText($cfgOrig)
	$res:=This._call($STAR; "query_entities"; New object("dataclass"; "Customer"))
	This._ok($r; "exposure_config_restored_200"; ($res.status=200) && ($res.env.ok=True))

	// 23c. adversarial-review regressions (commit eadf28f review).
	// (a) relation-name projection must NOT dump related entities (§6 scalar-
	//     only) — attributes:["orders"] yields {} for that row, no leak.
	$res:=This._call($STAR; "query_entities"; New object("dataclass"; "Customer"; \
		"filter"; "name = :1"; "params"; New collection("Acme Co"); \
		"attributes"; New collection("orders")))
	This._ok($r; "proj_relation_name_stripped"; ($res.status=200) && ($res.env.data[0].orders=Null) && ($res.env.data[0].ID=Null))

	// (b) dotted relation path stripped too
	$res:=This._call($STAR; "query_entities"; New object("dataclass"; "Customer"; \
		"filter"; "name = :1"; "params"; New collection("Acme Co"); \
		"attributes"; New collection("orders.total")))
	This._ok($r; "proj_dotted_path_stripped"; ($res.status=200) && ($res.env.data[0].total=Null) && ($res.env.data[0].orders=Null))

	// (c) filter referencing an unexposed field is refused (value-oracle guard)
	$res:=This._call($STAR; "query_entities"; New object("dataclass"; "Customer"; \
		"filter"; "internalNote = :1"; "params"; New collection("hush")))
	This._ok($r; "filter_unexposed_field_capdenied"; ($res.status=403) && ($res.env.error.code="CAP_DENIED"))

	// (d) filter with a quoted literal that spells an unexposed field name is
	//     fine — it's a value, not a field reference
	$res:=This._call($STAR; "query_entities"; New object("dataclass"; "Customer"; \
		"filter"; "name = 'internalNote'"))
	This._ok($r; "filter_quoted_literal_ok"; ($res.status=200) && ($res.env.ok=True))

	// (e) orderBy on an unexposed field is refused
	$res:=This._call($STAR; "query_entities"; New object("dataclass"; "Customer"; \
		"orderBy"; "internalNote asc"))
	This._ok($r; "orderby_unexposed_field_capdenied"; ($res.status=403) && ($res.env.error.code="CAP_DENIED"))

	// (f) orderBy on an exposed field still works
	$res:=This._call($STAR; "query_entities"; New object("dataclass"; "Customer"; "orderBy"; "name asc"))
	This._ok($r; "orderby_exposed_field_ok"; ($res.status=200) && ($res.env.ok=True))

	// (g) empty projection must return {}, never toObject("")=all. Requesting
	//     ONLY an unexposed field leaves the projection empty; the row must come
	//     back with no fields, not a full dump of the (exposed) columns.
	$res:=This._call($STAR; "query_entities"; New object("dataclass"; "Customer"; \
		"filter"; "name = :1"; "params"; New collection("Acme Co"); \
		"attributes"; New collection("internalNote")))
	This._ok($r; "empty_projection_no_dump"; ($res.status=200) && ($res.env.meta.total=1) && ($res.env.data[0].name=Null) && ($res.env.data[0].ID=Null) && ($res.env.data[0].internalNote=Null))

	// (h) case-insensitive blacklist: lowercase config name still hides the
	//     canonically-cased table (fail-open regression guard)
	This._patchConfig($cfgFile; $cfgOrig; "BLACKLIST_TABLES"; New collection("order"))
	$res:=This._call($STAR; "query_entities"; New object("dataclass"; "Order"))
	This._ok($r; "blacklist_case_insensitive"; ($res.status=403) && ($res.env.error.code="CAP_DENIED"))

	// (i) WHITELIST_TABLES as a bare string is coerced to a one-table list —
	//     must NOT fail open to "all". Customer exposed, Order denied.
	This._patchConfig($cfgFile; $cfgOrig; "WHITELIST_TABLES"; "Customer")
	$res:=This._call($STAR; "query_entities"; New object("dataclass"; "Customer"))
	This._ok($r; "whitelist_string_coerced_customer"; ($res.status=200) && ($res.env.ok=True))
	$res:=This._call($STAR; "query_entities"; New object("dataclass"; "Order"))
	This._ok($r; "whitelist_string_not_failopen"; ($res.status=403) && ($res.env.error.code="CAP_DENIED"))

	// (i2) genuinely malformed WHITELIST_TABLES (an object) fails CLOSED
	This._patchConfig($cfgFile; $cfgOrig; "WHITELIST_TABLES"; New object("bogus"; True))
	$res:=This._call($STAR; "query_entities"; New object("dataclass"; "Customer"))
	This._ok($r; "whitelist_object_failclosed"; ($res.status=403) && ($res.env.error.code="CAP_DENIED"))

	// (j) exposure denial and capability denial are indistinguishable (no
	//     table-existence oracle): both are CAP_DENIED with the same message.
	var $hidden : Object
	var $ungranted : Object
	This._patchConfig($cfgFile; $cfgOrig; "BLACKLIST_TABLES"; New collection("Order"))
	$hidden:=This._call($STAR; "query_entities"; New object("dataclass"; "Order"))
	$cfgFile.setText($cfgOrig)
	$ungranted:=This._call($RO; "query_entities"; New object("dataclass"; "Order"))
	This._ok($r; "denial_messages_indistinguishable"; \
		($hidden.env.error.code="CAP_DENIED") && ($ungranted.env.error.code="CAP_DENIED") && \
		($hidden.env.error.message=$ungranted.env.error.message))

	$cfgFile.setText($cfgOrig)
	$res:=This._call($STAR; "query_entities"; New object("dataclass"; "Customer"))
	This._ok($r; "regression_config_restored_200"; ($res.status=200) && ($res.env.ok=True))

	// 24. transport gates + rate limit — pure helpers, testable headless.
	// dispatch() itself needs a real web server; the curl suite covers it.
	var $tcfg : Object
	$tcfg:=New object("REQUIRE_HTTPS"; True; "MAX_BODY_SIZE"; 100)
	$res:=cs.MCP_Handler.me._checkTransport($tcfg; False; 10)
	This._ok($r; "transport_https_required_denied"; ($res#Null) && ($res.status=403) && ($res.env.error.code="CAP_DENIED"))
	$res:=cs.MCP_Handler.me._checkTransport($tcfg; True; 10)
	This._ok($r; "transport_https_ok_passes"; ($res=Null))
	$res:=cs.MCP_Handler.me._checkTransport($tcfg; True; 101)
	This._ok($r; "transport_body_oversize_badparams"; ($res#Null) && ($res.status=400) && ($res.env.error.code="BAD_PARAMS"))

	// Rate limit: fixed one-minute window; can misfire only if the test
	// straddles a minute boundary between these five calls (vanishingly rare).
	var $i : Integer
	var $rateOK : Boolean
	$rateOK:=True
	For ($i; 1; 3)
		$rateOK:=$rateOK && cs.MCP_Handler.me._checkRate("tok_test_rate"; 3)
	End for
	This._ok($r; "rate_under_limit_allowed"; $rateOK)
	This._ok($r; "rate_over_limit_denied"; (Not(cs.MCP_Handler.me._checkRate("tok_test_rate"; 3))))
	This._ok($r; "rate_zero_unlimited"; cs.MCP_Handler.me._checkRate("tok_test_rate"; 0))
	This._ok($r; "rate_other_token_unaffected"; cs.MCP_Handler.me._checkRate("tok_test_other"; 3))

	// 25. call_method arg-spec validation (gate 4) + digest discovery.
	// echo_upper's spec: one REQUIRED text arg.
	$res:=This._call($FULL; "call_method"; New object("name"; "echo_upper"; "args"; New collection("hello")))
	This._ok($r; "call_echo_upper_200"; ($res.status=200) && ($res.env.data.result.upper="HELLO"))

	$res:=This._call($FULL; "call_method"; New object("name"; "echo_upper"))
	This._ok($r; "call_missing_required_badparams"; ($res.status=400) && ($res.env.error.code="BAD_PARAMS"))

	$res:=This._call($FULL; "call_method"; New object("name"; "echo_upper"; "args"; New collection(42)))
	This._ok($r; "call_wrong_type_badparams"; ($res.status=400) && ($res.env.error.code="BAD_PARAMS"))

	$res:=This._call($FULL; "call_method"; New object("name"; "ping"; "args"; New collection("a"; "b")))
	This._ok($r; "call_too_many_args_badparams"; ($res.status=400) && ($res.env.error.code="BAD_PARAMS"))

	// digest: every token sees the 3 fixture actions, spec sans host method name
	$res:=This._call($FULL; "get_schema_digest"; New object)
	This._ok($r; "digest_callable_actions_3"; ($res.env.data.callable_actions.length=3))
	This._ok($r; "digest_callable_no_method_leak"; ($res.env.data.callable_actions[0].method=Null))
	This._ok($r; "digest_callable_has_purpose"; (Length(String($res.env.data.callable_actions[0].purpose))>0))

	// digest: the ro token sees the same 3 — callable_actions reports the
	// deployment's whitelist, which no capability narrows.
	$res:=This._call($RO; "get_schema_digest"; New object)
	This._ok($r; "digest_callable_ro_same_3"; ($res.env.data.callable_actions.length=3))


	// tally
	var $passed : Integer
	$passed:=0
	var $c : Object
	For each ($c; $r.cases)
		if ($c.pass)
			$passed:=$passed+1
		end if
	End for each
	$r.total:=$r.cases.length
	$r.passed:=$passed
	$r.failed:=$r.total-$passed
	return $r

// _call: convenience to build a v:1 envelope and invoke handle().
Function _call($token : Text; $action : Text; $params : Object) : Object
	return cs.MCP_Handler.me.handle($token; New object("v"; 1; "action"; $action; "params"; $params))

Function _ok($r : Object; $name : Text; $cond : Boolean)
	$r.cases.push(New object("name"; $name; "pass"; ($cond=True)))

// _patchConfig: rewrite the host config file with ONE setting changed from the
// pristine original (patches never stack). Used by the config-gate cases.
Function _patchConfig($file : 4D.File; $orig : Text; $key : Text; $value : Variant)
	var $cfg : Object
	$cfg:=JSON Parse($orig)
	$cfg[$key].value:=$value
	$file.setText(JSON Stringify($cfg))
