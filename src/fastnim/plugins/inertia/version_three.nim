## Inertia.js v3 server adapter for FastNim applications.
##
## Install ``inertiaPlugin`` and return pages with ``inertia`` from ordinary
## route handlers. The plugin emits HTML for initial visits and Inertia page
## JSON for requests carrying ``X-Inertia: true``.
## Add common page data with ``app.addMiddleware(shareInertiaProps(...))``.

import std/[json, strutils, tables, uri]

import chronos

import ../../context/http, ../../params/extract, ../../plugin, ../../routing/router

const
  InertiaHeader* = "x-inertia" ## Identifies Inertia requests and responses.
  InertiaVersionHeader* = "x-inertia-version" ## Carries the asset version.
  InertiaLocationHeader* = "x-inertia-location" ## Requests a full-page visit.
  InertiaRedirectHeader* = "x-inertia-redirect" ## Requests a fragment-preserving Inertia visit.
  InertiaPartialComponentHeader* = "x-inertia-partial-component"
  InertiaPartialDataHeader* = "x-inertia-partial-data"
  InertiaPartialExceptHeader* = "x-inertia-partial-except"
  InertiaExceptOncePropsHeader* = "x-inertia-except-once-props"
  InertiaErrorBagHeader* = "x-inertia-error-bag"
  InertiaPurposeHeader* = "purpose"

type
  InertiaRootTemplate* = proc(pageJson: string): string {.closure.}
    ## Renders the initial HTML document around script-safe page JSON.
  InertiaSharedPropsProc* = proc(request: Request): JsonNode {.
    closure, gcsafe, raises: [CatchableError]
  .} ## Produces shared page props for one request.
  InertiaPropResolver* = proc(request: Request): Future[JsonNode] {.
    closure, async: (raises: [CatchableError])
  .} ## Resolves one prop only when the v3 request asks for it.

  InertiaPropMode* {.pure.} = enum ## Server evaluation behavior for one prop.
    Regular ## Resolve on full visits and when selected by a partial reload.
    Always ## Resolve on every visit, ignoring partial reload filters.
    Optional ## Resolve only when selected by a partial reload.
    Deferred ## Skip full visits and resolve on a follow-up partial reload.
    Merge ## Resolve and append/merge on partial reloads.
    Prepend ## Resolve and prepend on partial reloads.
    DeepMerge ## Resolve and deep-merge on partial reloads.
    Once ## Resolve once unless the client says it already has the prop.

  InertiaProp* = object ## One lazily or eagerly resolved v3 page prop.
    name*: string ## Top-level key in the page props object.
    mode*: InertiaPropMode ## Controls when the resolver runs.
    group*: string ## Deferred group name; defaults to "default".
    onceKey*: string ## Client cache key for once props; defaults to the prop name.
    expiresAt*: float ## Once-prop expiration in Unix milliseconds; negative means no expiry.
    resolver*: InertiaPropResolver ## Produces the JSON value.

  InertiaSsrResult* = object ## Rendered output returned by an Inertia SSR service.
    head*: seq[string] ## Raw HTML elements inserted into the document head.
    body*: string ## Raw SSR markup replacing the page script and app root.
  InertiaSsrRenderer* = proc(pageJson: string): Future[InertiaSsrResult] {.
    closure, async: (raises: [CatchableError])
  .} ## Sends the page object to an SSR service and returns rendered markup.
  InertiaSsrRootTemplate* = proc(
    head: openArray[string], body: string
  ): string {.closure.} ## Places SSR head elements and body markup in the document.

  InertiaOptions* = object ## Configuration installed by ``inertiaPlugin``.
    version*: string ## Identifier changed whenever client assets change.
    rootTemplate*: InertiaRootTemplate ## Renders the initial HTML document.
    pageMetadata*: JsonNode ## Default v3 page-object metadata.
    ssrRenderer*: InertiaSsrRenderer ## Optional callback to an SSR service.
    ssrRootTemplate*: InertiaSsrRootTemplate ## Root document template for SSR markup.

proc defaultInertiaRootTemplate*(pageJson: string): string =
  ## Renders a minimal HTML shell that loads ``/assets/app.js``.
  ##
  ## Supply a custom ``rootTemplate`` when the application uses a different
  ## asset path or needs additional head markup.
  """<!doctype html>
<html>
  <head>
    <meta charset="utf-8">
    <meta name="viewport" content="width=device-width, initial-scale=1">
    <script type="module" src="/assets/app.js"></script>
  </head>
  <body>
    <script data-page="app" type="application/json">""" &
    pageJson & """</script>
    <div id="app"></div>
  </body>
</html>"""

proc defaultInertiaSsrRootTemplate*(
    head: openArray[string], body: string
): string =
  ## Renders an HTML shell around markup returned by an Inertia SSR service.
  result = """<!doctype html>
<html>
  <head>
    <meta charset="utf-8">
    <meta name="viewport" content="width=device-width, initial-scale=1">
    <script type="module" src="/assets/app.js"></script>
"""
  for item in head:
    result.add("    " & item & "\n")
  result.add("  </head>\n  <body>\n")
  result.add(body)
  result.add("\n  </body>\n</html>")

proc initInertiaOptions*(
    version = "",
    rootTemplate: InertiaRootTemplate = defaultInertiaRootTemplate,
    pageMetadata = newJObject(),
    ssrRenderer: InertiaSsrRenderer = nil,
    ssrRootTemplate: InertiaSsrRootTemplate = defaultInertiaSsrRootTemplate,
): InertiaOptions =
  ## Creates Inertia configuration.
  ##
  ## ``version`` should change whenever client assets change. Register shared
  ## page props separately with ``shareInertiaProps`` middleware.
  if rootTemplate.isNil:
    raise newException(ValueError, "Inertia root template cannot be nil")
  if ssrRootTemplate.isNil:
    raise newException(ValueError, "Inertia SSR root template cannot be nil")
  if pageMetadata.kind != JObject:
    raise newException(ValueError, "Inertia page metadata must be a JSON object")
  InertiaOptions(
    version: version,
    rootTemplate: rootTemplate,
    pageMetadata: pageMetadata.copy(),
    ssrRenderer: ssrRenderer,
    ssrRootTemplate: ssrRootTemplate,
  )

proc inertia*(
    component: string,
    props = newJObject(),
    status = 200,
    metadata = newJObject(),
): Response =
  ## Creates an Inertia page response for a route handler.
  ##
  ## The installed plugin turns this intermediate response into HTML or page
  ## JSON according to the incoming request. Metadata supplies v3 page-object
  ## fields such as merge, deferred, once, scroll, and history data.
  if component.len == 0:
    raise newException(ValueError, "Inertia component cannot be empty")
  if props.kind != JObject:
    raise newException(ValueError, "Inertia props must be a JSON object")
  if metadata.kind != JObject:
    raise newException(ValueError, "Inertia page metadata must be a JSON object")
  result = initResponse(
    $(%*{"component": component, "props": props, "_fastnimMetadata": metadata})
  )
  result.status = status
  result.setHeader("content-type", "application/json; charset=utf-8")
  result.setHeader("x-fastnim-inertia-page", "true")

proc isInertiaRequest*(request: Request): bool =
  ## Returns true when ``request`` was made by an Inertia client.
  ##
  ## Such requests must receive a valid Inertia response — a page created
  ## with ``inertia``, a redirect, or ``inertiaLocation``. Answering them
  ## with plain JSON makes the client show its "must receive a valid Inertia
  ## response" error modal instead.
  request.header(InertiaHeader).toLowerAscii() == "true"

proc inertiaLocation*(url: string): Response =
  ## Creates a response that makes the Inertia client perform a full-page visit.
  if url.len == 0:
    raise newException(ValueError, "Inertia location cannot be empty")
  result = initResponse(statusConflict)
  result.setHeader(InertiaLocationHeader, url)

proc requestUrl(request: Request): string =
  result = request.path
  var separator = '?'
  for key, value in request.queryParamPairs():
    result.add(separator)
    separator = '&'
    result.add(encodeUrl(key))
    result.add('=')
    result.add(encodeUrl(value))

proc addVary(response: var Response, name: string) =
  let current = response.headers.getOrDefault("vary")
  for value in current.split(','):
    if value.strip().toLowerAscii() == name.toLowerAscii():
      return
  if current.len == 0:
    response.setHeader("vary", name)
  else:
    response.setHeader("vary", current & ", " & name)

proc headerNames(request: Request, name: string): seq[string] =
  for raw in request.header(name).split(','):
    let value = raw.strip()
    if value.len > 0:
      result.add(value)

proc pathSelected(path: string, names: openArray[string], branch: bool): bool =
  for name in names:
    if name == path or path.startsWith(name & ".") or
        (branch and name.startsWith(path & ".")):
      return true

proc pathExcluded(path: string, names: openArray[string]): bool =
  for name in names:
    if name == path or path.startsWith(name & "."):
      return true

proc filterProp(
    value: JsonNode,
    path: string,
    only, excluded: openArray[string],
    hasOnly, force: bool,
): tuple[value: JsonNode, included: bool] =
  if force:
    return (value.copy(), true)
  if pathExcluded(path, excluded):
    return (newJNull(), false)
  if value.kind == JObject:
    result.value = newJObject()
    for name, child in value:
      let filtered = filterProp(
        child, if path.len == 0: name else: path & "." & name, only, excluded,
        hasOnly, false
      )
      if filtered.included:
        result.value[name] = filtered.value
    result.included = result.value.len > 0 or
      (value.len == 0 and (not hasOnly or pathSelected(path, only, true)))
    return
  if not value.isNil and value.kind == JArray:
    result.value = newJArray()
    for index, child in value.elems:
      let filtered = filterProp(
        child, path & "." & $index, only, excluded, hasOnly, false
      )
      if filtered.included:
        result.value.add(filtered.value)
      else:
        result.value.add(newJNull())
    result.included = result.value.len > 0 and
      (not hasOnly or pathSelected(path, only, true) or
        pathSelected(path, only, false))
    return
  result.included = not hasOnly or pathSelected(path, only, false)
  if result.included:
    result.value = value.copy()

proc namesFromJson(value: JsonNode): seq[string] =
  if not value.isNil and value.kind == JArray:
    for item in value:
      if item.kind == JString:
        result.add(item.getStr())

proc deferredNames(metadata: JsonNode): seq[string] =
  let groups = metadata.getOrDefault("deferredProps")
  if not groups.isNil and groups.kind == JObject:
    for _, keys in groups:
      result.add(namesFromJson(keys))

proc oncePropNames(metadata: JsonNode): Table[string, string] =
  result = initTable[string, string]()
  let entries = metadata.getOrDefault("onceProps")
  if not entries.isNil and entries.kind == JObject:
    for key, entry in entries:
      if entry.kind == JObject and entry.hasKey("prop") and entry["prop"].kind == JString:
        result[key] = entry["prop"].getStr()

proc requestedProps(
    request: Request, component: string, props, metadata: JsonNode
): tuple[props: JsonNode, isPartial: bool] =
  result.props = newJObject()
  result.isPartial = request.isInertiaRequest() and
    request.header(InertiaPartialComponentHeader) == component
  let hasOnly = result.isPartial and request.header(InertiaPartialDataHeader).len > 0
  let only = if hasOnly: request.headerNames(InertiaPartialDataHeader) else: @[]
  let excluded =
    if result.isPartial: request.headerNames(InertiaPartialExceptHeader) else: @[]
  let always = namesFromJson(metadata.getOrDefault("alwaysProps"))
  let optional = namesFromJson(metadata.getOrDefault("optionalProps"))
  let deferred = deferredNames(metadata)
  let once = oncePropNames(metadata)
  let exceptOnce = request.headerNames(InertiaExceptOncePropsHeader)

  for name, value in props:
    let isAlways = name == "errors" or name in always
    if name in optional and not result.isPartial:
      continue
    if name in optional and result.isPartial and not hasOnly and excluded.len == 0:
      continue
    if name in deferred and not result.isPartial:
      continue
    var skipOnce = false
    for onceKey, propName in once:
      if propName == name and onceKey in exceptOnce and
          not pathSelected(propName, only, false):
        skipOnce = true
    if skipOnce:
      continue
    let filtered = filterProp(value, name, only, excluded, hasOnly, isAlways)
    if filtered.included:
      result.props[name] = filtered.value
  if "errors" notin result.props:
    result.props["errors"] = newJObject()

proc inertiaProp*(
    name: string,
    resolver: InertiaPropResolver,
    mode = InertiaPropMode.Regular,
    group = "default",
    onceKey = "",
    expiresAt = -1.0,
): InertiaProp =
  ## Declares a request-aware property resolver for inertiaAsync.
  if name.len == 0 or resolver.isNil:
    raise newException(ValueError, "Inertia prop needs a name and resolver")
  if mode == InertiaPropMode.Deferred and group.len == 0:
    raise newException(ValueError, "deferred Inertia props need a group")
  if mode != InertiaPropMode.Once and onceKey.len > 0:
    raise newException(ValueError, "onceKey is only valid for once props")
  if mode == InertiaPropMode.Once and expiresAt < 0.0 and expiresAt != -1.0:
    raise newException(ValueError, "once-prop expiry must be non-negative or omitted")
  InertiaProp(
    name: name,
    mode: mode,
    group: group,
    onceKey: if onceKey.len > 0: onceKey else: name,
    expiresAt: expiresAt,
    resolver: resolver,
  )

proc inertiaProp*(
    name: string,
    value: JsonNode,
    mode = InertiaPropMode.Regular,
    group = "default",
    onceKey = "",
    expiresAt = -1.0,
): InertiaProp =
  ## Declares a constant JSON prop with v3 evaluation behavior.
  let copiedValue = value.copy()
  let resolver: InertiaPropResolver = proc(
      request: Request
  ): Future[JsonNode] {.async: (raises: [CatchableError]).} =
    copiedValue.copy()
  inertiaProp(name, resolver, mode, group, onceKey, expiresAt)

proc appendUnique(target: var JsonNode, value: string) =
  if target.isNil or target.kind != JArray:
    target = newJArray()
  for item in target:
    if item.kind == JString and item.getStr() == value:
      return
  target.add(newJString(value))

proc addDeferred(metadata: var JsonNode, group, name: string) =
  var groups = metadata.getOrDefault("deferredProps")
  if groups.isNil or groups.kind != JObject:
    groups = newJObject()
  var names = groups.getOrDefault(group)
  names.appendUnique(name)
  groups[group] = names
  metadata["deferredProps"] = groups

proc addMetadataProp(metadata: var JsonNode, key, name: string) =
  var entries = metadata.getOrDefault(key)
  entries.appendUnique(name)
  metadata[key] = entries

proc addOnce(metadata: var JsonNode, prop: InertiaProp) =
  var entries = metadata.getOrDefault("onceProps")
  if entries.isNil or entries.kind != JObject:
    entries = newJObject()
  let expiry =
    if prop.expiresAt < 0: newJNull() else: newJFloat(prop.expiresAt)
  entries[prop.onceKey] = %*{"prop": prop.name, "expiresAt": expiry}
  metadata["onceProps"] = entries

proc resolveInertiaProps(
    request: Request,
    component: string,
    props: seq[InertiaProp],
    status = 200,
    metadata = newJObject(),
): Future[Response] {.async: (raises: [CatchableError]).} =
  ## Resolves v3 props according to full visits, partial reloads, and prop modes.
  ##
  ## Deferred resolvers run only on the matching follow-up partial reload.
  if component.len == 0:
    raise newException(ValueError, "Inertia component cannot be empty")
  if metadata.kind != JObject:
    raise newException(ValueError, "Inertia page metadata must be a JSON object")
  var pageMetadata = metadata.copy()
  var candidates = newJObject()
  for prop in props:
    if prop.name.len == 0 or prop.resolver.isNil:
      raise newException(ValueError, "Inertia prop needs a name and resolver")
    if prop.name in candidates:
      raise newException(ValueError, "duplicate Inertia prop: " & prop.name)
    candidates[prop.name] = newJNull()
    case prop.mode
    of InertiaPropMode.Always:
      pageMetadata.addMetadataProp("alwaysProps", prop.name)
    of InertiaPropMode.Optional:
      pageMetadata.addMetadataProp("optionalProps", prop.name)
    of InertiaPropMode.Deferred:
      pageMetadata.addDeferred(prop.group, prop.name)
    of InertiaPropMode.Merge:
      pageMetadata.addMetadataProp("mergeProps", prop.name)
    of InertiaPropMode.Prepend:
      pageMetadata.addMetadataProp("prependProps", prop.name)
    of InertiaPropMode.DeepMerge:
      pageMetadata.addMetadataProp("deepMergeProps", prop.name)
    of InertiaPropMode.Once:
      pageMetadata.addOnce(prop)
    of InertiaPropMode.Regular:
      discard

  let selected = requestedProps(request, component, candidates, pageMetadata)
  var resolved = newJObject()
  var rescued = newJArray()
  for prop in props:
    if prop.name notin selected.props:
      continue
    try:
      resolved[prop.name] = await prop.resolver(request)
    except CatchableError:
      if prop.mode != InertiaPropMode.Deferred or not selected.isPartial:
        raise
      rescued.add(newJString(prop.name))
  if rescued.len > 0:
    pageMetadata["rescuedProps"] = rescued
  return inertia(component, resolved, status, pageMetadata)

proc inertiaAsync*(
    request: Request,
    component: string,
    props: openArray[InertiaProp],
    status = 200,
    metadata = newJObject(),
): Future[Response] {.raises: [].} =
  ## Resolves v3 props asynchronously, copying the input array before yielding.
  resolveInertiaProps(request, component, @props, status, metadata)

proc normalizeErrorBag(request: Request, props: var JsonNode) =
  if "errors" notin props or props["errors"].kind != JObject:
    return
  let errors = props["errors"]
  let requestedBag = request.header(InertiaErrorBagHeader)
  if "default" in errors:
    if requestedBag.len > 0:
      var scoped = newJObject()
      scoped[requestedBag] = errors["default"].copy()
      props["errors"] = scoped
    else:
      props["errors"] = errors["default"].copy()
  elif requestedBag.len > 0 and requestedBag in errors:
    var scoped = newJObject()
    scoped[requestedBag] = errors[requestedBag].copy()
    props["errors"] = scoped

proc applyResetHeaders(page: var JsonNode, request: Request)
proc applyScrollIntent(page: var JsonNode, request: Request)

proc preserveBigIntegers(value: JsonNode): JsonNode =
  const JsSafeInteger = 9_007_199_254_740_991'i64
  case value.kind
  of JInt:
    let number = value.getBiggestInt()
    if number > JsSafeInteger or number < -JsSafeInteger:
      result = newJObject()
      result["$bigint"] = newJString($number)
    else:
      result = value.copy()
  of JObject:
    result = newJObject()
    for key, child in value:
      result[key] = preserveBigIntegers(child)
  of JArray:
    result = newJArray()
    for child in value:
      result.add(preserveBigIntegers(child))
  else:
    result = value.copy()

proc pageJson(request: Request, response: Response, options: InertiaOptions): JsonNode =
  let routePage = parseJson(response.body)
  var metadata = options.pageMetadata.copy()
  let routeMetadata = routePage.getOrDefault("_fastnimMetadata")
  if not routeMetadata.isNil and routeMetadata.kind == JObject:
    for key, value in routeMetadata:
      metadata[key] = value.copy()
  let requested = requestedProps(
    request, routePage["component"].getStr(), routePage["props"], metadata
  )
  var props = requested.props
  request.normalizeErrorBag(props)
  if metadata.getOrDefault("preserveBigIntegers").getBool(false):
    props = preserveBigIntegers(props)
  let component = routePage["component"].getStr()
  result = %*{
    "component": component,
    "props": props,
    "url": requestUrl(request),
    "version": options.version,
  }
  let internal = ["alwaysProps", "optionalProps"]
  for key, value in metadata:
    if key notin internal and (key != "deferredProps" or not requested.isPartial):
      result[key] = value.copy()
  result.applyScrollIntent(request)
  result.applyResetHeaders(request)

proc applyScrollIntent(page: var JsonNode, request: Request) =
  let intent = request.header("x-inertia-infinite-scroll-merge-intent").toLowerAscii()
  if intent notin ["append", "prepend"] or
      not page.hasKey("scrollProps") or page["scrollProps"].kind != JObject:
    return
  let destination =
    if intent == "prepend": "prependProps"
    else: "mergeProps"
  let other = if destination == "prependProps": "mergeProps" else: "prependProps"
  var target = page.getOrDefault(destination)
  if target.isNil or target.kind != JArray:
    target = newJArray()
  var source = page.getOrDefault(other)
  if source.isNil or source.kind != JArray:
    source = newJArray()
  for scrollPath, _ in page["scrollProps"]:
    let mergePath = scrollPath & ".data"
    var found = false
    var retained = newJArray()
    for item in source:
      if item.kind == JString and item.getStr() == mergePath:
        if not found:
          target.add(item.copy())
          found = true
      else:
        retained.add(item.copy())
    source = retained
    if not found and mergePath notin namesFromJson(target):
      target.add(newJString(mergePath))
  page[destination] = target
  page[other] = source

proc applyResetHeaders(page: var JsonNode, request: Request) =
  let resets = request.headerNames("x-inertia-reset")
  if resets.len == 0:
    return
  for field in ["mergeProps", "prependProps", "deepMergeProps"]:
    if page.hasKey(field) and page[field].kind == JArray:
      var retained = newJArray()
      for item in page[field]:
        if item.kind != JString or item.getStr() notin resets:
          retained.add(item.copy())
      page[field] = retained
  if page.hasKey("matchPropsOn") and page["matchPropsOn"].kind == JArray:
    var retained = newJArray()
    for item in page["matchPropsOn"]:
      var reset = false
      if item.kind == JString:
        for name in resets:
          if item.getStr() == name or item.getStr().startsWith(name & "."):
            reset = true
      if not reset:
        retained.add(item.copy())
    page["matchPropsOn"] = retained
  if page.hasKey("scrollProps") and page["scrollProps"].kind == JObject:
    for propName in resets:
      if propName in page["scrollProps"] and page["scrollProps"][propName].kind == JObject:
        page["scrollProps"][propName]["reset"] = newJBool(true)

proc mergeSharedProps(response: var Response, sharedProps: JsonNode) =
  if response.headers.getOrDefault("x-fastnim-inertia-page") != "true":
    return
  if sharedProps.kind != JObject:
    raise newException(ValueError, "Inertia shared props must be a JSON object")
  let routePage = parseJson(response.body)
  var props = sharedProps.copy()
  for name, value in routePage["props"]:
    props[name] = value.copy()
  var mergedPage = routePage
  mergedPage["props"] = props
  var metadata = mergedPage.getOrDefault("_fastnimMetadata")
  if metadata.isNil or metadata.kind != JObject:
    metadata = newJObject()
  var sharedNames = namesFromJson(metadata.getOrDefault("sharedProps"))
  for name, _ in sharedProps:
    if name notin sharedNames:
      sharedNames.add(name)
  var sharedKeys = newJArray()
  for name in sharedNames:
    sharedKeys.add(newJString(name))
  metadata["sharedProps"] = sharedKeys
  mergedPage["_fastnimMetadata"] = metadata
  response.body = $mergedPage

proc shareInertiaProps*(provider: InertiaSharedPropsProc): Middleware =
  ## Creates middleware that adds request-specific shared props to Inertia pages.
  ##
  ## Route props take precedence over shared values. The provider is called only
  ## when the downstream response is an Inertia page.
  if provider.isNil:
    raise newException(ValueError, "Inertia shared props provider cannot be nil")
  result = proc(
      request: Request, next: NextHandler
  ): Future[Response] {.async: (raises: [CatchableError]).} =
    result = await next(request)
    if result.headers.getOrDefault("x-fastnim-inertia-page") == "true":
      result.mergeSharedProps(provider(request))

proc shareInertiaProps*(props: JsonNode): Middleware =
  ## Creates middleware that adds the same shared props to every Inertia page.
  ##
  ## Route props take precedence over shared values.
  if props.kind != JObject:
    raise newException(ValueError, "Inertia shared props must be a JSON object")
  let sharedProps = props.copy()
  result = proc(
      request: Request, next: NextHandler
  ): Future[Response] {.async: (raises: [CatchableError]).} =
    result = await next(request)
    result.mergeSharedProps(sharedProps)

proc scriptSafeJson(page: JsonNode): string =
  ($page).replace("/", "\\/")

proc inertiaMiddleware(options: InertiaOptions): Middleware =
  result = proc(
      request: Request, next: NextHandler
  ): Future[Response] {.async: (raises: [CatchableError]).} =
    let isInertia = request.isInertiaRequest()
    let clientVersion = request.header(InertiaVersionHeader)
    if isInertia and request.method == HttpMethod.Get and clientVersion.len > 0 and
        clientVersion != options.version:
      result = inertiaLocation(requestUrl(request))
      result.setHeader(InertiaVersionHeader, options.version)
      return

    result = await next(request)
    let redirectTarget = result.headers.getOrDefault("location")
    if isInertia and result.status in [301, 302, 303, 307, 308] and
        '#' in redirectTarget and
        request.header(InertiaPurposeHeader).toLowerAscii() != "prefetch":
      result.status = 409
      result.body = ""
      result.headers.del("location")
      result.headers.del(InertiaHeader)
      result.setHeader(InertiaRedirectHeader, redirectTarget)
      return

    if isInertia and request.method in {
        HttpMethod.Post, HttpMethod.Put, HttpMethod.Patch, HttpMethod.Delete, HttpMethod.Query
      } and result.status == 302:
      result.status = 303

    if result.headers.getOrDefault("x-fastnim-inertia-page") != "true":
      return

    result.headers.del("x-fastnim-inertia-page")
    var page: JsonNode
    {.cast(gcsafe), cast(raises: [CatchableError]).}:
      page = pageJson(request, result, options)
    if isInertia:
      result.body = $page
      result.setHeader("content-type", "application/json; charset=utf-8")
      result.setHeader(InertiaHeader, "true")
      result.addVary("X-Inertia")
    else:
      let safePageJson = scriptSafeJson(page)
      if options.ssrRenderer.isNil:
        {.cast(gcsafe), cast(raises: [CatchableError]).}:
          result.body = options.rootTemplate(safePageJson)
      else:
        try:
          let rendered = await options.ssrRenderer($page)
          {.cast(gcsafe), cast(raises: [CatchableError]).}:
            result.body = options.ssrRootTemplate(rendered.head, rendered.body)
        except CatchableError:
          {.cast(gcsafe), cast(raises: [CatchableError]).}:
            result.body = options.rootTemplate(safePageJson)
      result.setHeader("content-type", "text/html; charset=utf-8")
      result.addVary("X-Inertia")

proc inertiaPlugin*(
    options = initInertiaOptions(), name = "inertia", version = "0.1.0"
): Plugin =
  ## Creates the Inertia.js protocol plugin.
  initPlugin(
    name,
    version,
    proc(app: Application) =
      app.addMiddleware(inertiaMiddleware(options), priority = -50),
  )
