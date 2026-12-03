## Swappable server-side template backends for FastNim.

import std/[json, macros, os, strutils, tables]

import ../context/http
import ../context/state
import ../plugin
import ../routing/router

const TemplateRegistryKey = "fastnim.templates.registry.v1"

type
  TemplateRenderProc* = proc(
    templateName: string, context: JsonNode, directories: seq[string]
  ): string {.closure, raises: [CatchableError].}
    ## Synchronously renders a named template using an object context.
  TemplatePrepareProc* = proc(directories: seq[string]) {.closure, raises: [CatchableError].}
    ## Loads or compiles backend resources during plugin installation.
  TemplateBackend* = object ## A backend adapter registered on an application.
    alias*: string ## Name used by ``render``'s ``using`` parameter.
    directories*: seq[string] ## Search directories passed to the backend.
    renderTemplate*: TemplateRenderProc ## Backend renderer.
    prepare*: TemplatePrepareProc ## Optional startup preparation callback.
    isDefault*: bool ## Whether this backend is the application's default.
  TemplateRegistry = ref object
    backends: Table[string, TemplateBackend]
    defaultAlias: string

proc registry(context: Context): TemplateRegistry =
  if not context.has(TemplateRegistryKey):
    context.setContext(TemplateRegistryKey, TemplateRegistry(
      backends: initTable[string, TemplateBackend]()))
  context.get(TemplateRegistryKey, TemplateRegistry)

proc templateBackendPlugin*(
    alias: string,
    renderer: TemplateRenderProc,
    directories = @["templates"],
    isDefault = false,
    version = "0.1.0",
    prepare: TemplatePrepareProc = nil,
): Plugin =
  ## Creates a plugin that registers one template backend under ``alias``.
  ##
  ## Implement this adapter to connect another Nim template engine. Directories
  ## are passed to the renderer in their configured search order.
  if alias.len == 0:
    raise newException(ValueError, "template backend alias cannot be empty")
  if renderer.isNil:
    raise newException(ValueError, "template backend renderer cannot be nil")
  if directories.len == 0:
    raise newException(ValueError, "template backend needs a search directory")
  initPlugin(
    "templates:" & alias,
    version,
    proc(app: Application) =
      let backends = registry(app.context)
      if alias in backends.backends:
        raise newException(ValueError, "template backend alias is already registered: " & alias)
      if isDefault and backends.defaultAlias.len > 0:
        raise newException(ValueError, "a default template backend is already registered")
      if not prepare.isNil:
        prepare(directories)
      let backend = TemplateBackend(
        alias: alias,
        directories: directories,
        renderTemplate: renderer,
        prepare: prepare,
        isDefault: isDefault,
      )
      backends.backends[alias] = backend
      if isDefault:
        backends.defaultAlias = alias,
  )

proc render*(
    request: Request,
    templateName: string,
    context: JsonNode = newJObject(),
    status = 200,
    `using` = "",
): Response {.raises: [CatchableError].} =
  ## Renders a template with the selected backend and returns an HTML response.
  ##
  ## ``context`` must be a JSON object. ``using`` selects a registered alias;
  ## when omitted, the app's default backend is used.
  if context.kind != JObject:
    raise newException(ValueError, "template context must be a JSON object")
  if request.context.isNil or not request.context.has(TemplateRegistryKey):
    raise newException(ValueError, "no template backend is installed")
  let backends = request.context.get(TemplateRegistryKey, TemplateRegistry)
  let alias = if `using`.len > 0: `using` else: backends.defaultAlias
  if alias.len == 0:
    raise newException(ValueError, "no default template backend is registered")
  if alias notin backends.backends:
    raise newException(ValueError, "unknown template backend: " & alias)
  let backend = backends.backends[alias]
  result = html(backend.renderTemplate(templateName, context, backend.directories))
  result.status = status

type DtlNode = object
  kind: string
  value: string
  body: seq[ DtlNode ]
  alternate: seq[ DtlNode ]

type DtlSourceCache = ref object
  templates: Table[string, string]

proc tokenize(source: string): seq[string] {.raises: [CatchableError].} =
  var pos = 0
  while pos < source.len:
    var next = source.len
    for marker in ["{{", "{%", "{#"]:
      let found = source.find(marker, pos)
      if found >= 0 and found < next: next = found
    if next > pos: result.add(source[pos ..< next])
    if next == source.len: break
    let marker = source[next ..< next + 2]
    let closing = if marker == "{{": "}}" elif marker == "{%": "%}" else: "#}"
    let finish = source.find(closing, next + 2)
    if finish < 0:
      raise newException(ValueError, "unclosed template expression")
    if marker != "{#":
      let content = source[next + 2 ..< finish].strip()
      result.add((if marker == "{{": "var:" else: "tag:") & content)
    pos = finish + 2

proc parseNodes(tokens: seq[string], pos: var int, stops: openArray[string]): seq[DtlNode] {.raises: [CatchableError].}
proc parseIf(tokens: seq[string], pos: var int, condition: string): DtlNode {.raises: [CatchableError].}

proc parseIf(tokens: seq[string], pos: var int, condition: string): DtlNode {.raises: [CatchableError].} =
  result = DtlNode(kind: "if", value: condition)
  result.body = parseNodes(tokens, pos, ["elif", "else", "endif"])
  if pos < tokens.len and tokens[pos].startsWith("tag:elif "):
    let nextCondition = tokens[pos][8 .. ^1].strip()
    inc pos
    result.alternate = @[parseIf(tokens, pos, nextCondition)]
    return
  elif pos < tokens.len and tokens[pos].startsWith("tag:else"):
    inc pos
    result.alternate = parseNodes(tokens, pos, ["endif"])
  if pos >= tokens.len or not tokens[pos].startsWith("tag:endif"):
    raise newException(ValueError, "if tag is missing endif")
  inc pos

proc parseNodes(tokens: seq[string], pos: var int, stops: openArray[string]): seq[DtlNode] {.raises: [CatchableError].} =
  while pos < tokens.len:
    let token = tokens[pos]
    if token.startsWith("tag:"):
      let tag = token[4 .. ^1].splitWhitespace()[0]
      if tag in stops: return
      inc pos
      case tag
      of "if":
        result.add(parseIf(tokens, pos, token[6 .. ^1].strip()))
      of "for":
        let parts = token[8 .. ^1].splitWhitespace()
        if parts.len != 3 or parts[1] != "in":
          raise newException(ValueError, "for tag must use: for name in values")
        var node = DtlNode(kind: "for", value: parts[0] & "\n" & parts[2])
        node.body = parseNodes(tokens, pos, ["empty", "endfor"])
        if pos < tokens.len and tokens[pos].startsWith("tag:empty"):
          inc pos
          node.alternate = parseNodes(tokens, pos, ["endfor"])
        if pos >= tokens.len or not tokens[pos].startsWith("tag:endfor"):
          raise newException(ValueError, "for tag is missing endfor")
        inc pos
        result.add(node)
      of "block":
        let parts = token[9 .. ^1].splitWhitespace()
        if parts.len != 1: raise newException(ValueError, "block tag requires a name")
        var node = DtlNode(kind: "block", value: parts[0])
        node.body = parseNodes(tokens, pos, ["endblock"])
        if pos >= tokens.len or not tokens[pos].startsWith("tag:endblock"):
          raise newException(ValueError, "block tag is missing endblock")
        inc pos
        result.add(node)
      else:
        result.add(DtlNode(kind: "tag", value: token[4 .. ^1]))
    else:
      result.add(DtlNode(kind: if token.startsWith("var:"): "var" else: "text",
        value: if token.startsWith("var:"): token[4 .. ^1] else: token))
      inc pos

proc lookup(context: JsonNode, path: string): JsonNode =
  result = context
  for part in path.split('.'):
    if result.kind == JObject and part in result:
      result = result[part]
    elif result.kind == JArray:
      try: result = result[parseInt(part)]
      except CatchableError: return newJNull()
    else:
      return newJNull()

proc scalar(value: JsonNode): string =
  case value.kind
  of JString: result = value.getStr()
  of JNull: result = ""
  of JBool:
    if value.getBool(): result = "True" else: result = "False"
  of JObject, JArray: result = $value
  of JInt, JFloat: result = $value

proc escapeHtml(value: string): string =
  for ch in value:
    case ch
    of '&': result.add("&amp;")
    of '<': result.add("&lt;")
    of '>': result.add("&gt;")
    of '"': result.add("&quot;")
    of '\'': result.add("&#x27;")
    else: result.add(ch)

proc truthy(value: JsonNode): bool =
  case value.kind
  of JNull: false
  of JBool: value.getBool()
  of JInt: value.getInt() != 0
  of JFloat: value.getFloat() != 0
  of JString: value.getStr().len > 0
  of JArray, JObject: value.len > 0

proc expression(context: JsonNode, source: string): tuple[value: string, safe: bool] {.raises: [CatchableError].} =
  let parts = source.split('|')
  let first = parts[0].strip()
  var value = if first.len >= 2 and first[0] in {'"', '\''} and first[^1] == first[0]:
    %first[1 .. ^2]
  else:
    lookup(context, first)
  var safe = false
  for i in 1 ..< parts.len:
    let filter = parts[i].strip()
    let name = filter.split(':')[0].strip()
    case name
    of "lower": value = %scalar(value).toLowerAscii()
    of "upper": value = %scalar(value).toUpperAscii()
    of "title":
      var words: seq[string] = @[]
      for word in scalar(value).splitWhitespace(): words.add(word.capitalizeAscii())
      value = %words.join(" ")
    of "capfirst": value = %scalar(value).capitalizeAscii()
    of "length": value = %(if value.kind in {JArray, JObject}: value.len else: scalar(value).len)
    of "default", "default_if_none":
      let fallback = filter.split(':', maxsplit = 1)
      if fallback.len > 1 and (value.kind == JNull or (name == "default" and not truthy(value))):
        value = %fallback[1].strip(chars = {'"', '\''})
    of "escape":
      value = %escapeHtml(scalar(value))
      safe = true
    of "safe": safe = true
    else: raise newException(ValueError, "unsupported template filter: " & name)
  result.value = scalar(value)
  result.safe = safe

proc renderFile(name: string, context: JsonNode, templates: Table[string, string], inherited: Table[string, seq[DtlNode]]): string {.raises: [CatchableError].}

proc renderNodes(
    nodes: seq[DtlNode], context: JsonNode, templates: Table[string, string],
    blocks: Table[string, seq[DtlNode]]
): string {.raises: [CatchableError].}

proc renderNodes(
    nodes: seq[DtlNode], context: JsonNode, templates: Table[string, string],
    blocks: Table[string, seq[DtlNode]]
): string {.raises: [CatchableError].} =
  for node in nodes:
    case node.kind
    of "text": result.add(node.value)
    of "var":
      let value = expression(context, node.value)
      result.add(if value.safe: value.value else: escapeHtml(value.value))
    of "if":
      let condition = node.value.strip().splitWhitespace()
      var passes = false
      if condition.len == 1: passes = truthy(lookup(context, condition[0]))
      elif condition.len == 2 and condition[0] == "not": passes = not truthy(lookup(context, condition[1]))
      elif condition.len == 3:
        let left = lookup(context, condition[0])
        let right = if condition[2].len > 1 and condition[2][0] in {'"', '\''}:
          %condition[2][1 .. ^2]
        else: lookup(context, condition[2])
        case condition[1]
        of "==", "=": passes = left == right
        of "!=": passes = left != right
        of "in": passes = scalar(right).contains(scalar(left))
        else: raise newException(ValueError, "unsupported if operator: " & condition[1])
      result.add(renderNodes(if passes: node.body else: node.alternate, context, templates, blocks))
    of "for":
      let parts = node.value.split('\n')
      let items = lookup(context, parts[1])
      if items.kind == JArray and items.len > 0:
        for item in items:
          var nested = context.copy()
          nested[parts[0]] = item
          result.add(renderNodes(node.body, nested, templates, blocks))
      elif items.kind == JObject and items.len > 0:
        for key, item in items:
          var nested = context.copy()
          nested[parts[0]] = item
          result.add(renderNodes(node.body, nested, templates, blocks))
      else:
        result.add(renderNodes(node.alternate, context, templates, blocks))
    of "block":
      result.add(renderNodes(blocks.getOrDefault(node.value, node.body), context, templates, blocks))
    of "tag":
      let parts = node.value.splitWhitespace()
      if parts.len > 0 and parts[0] == "include":
        if parts.len != 2: raise newException(ValueError, "include tag requires a template name")
        let name = parts[1].strip(chars = {'"', '\''})
        result.add(renderFile(name, context, templates, blocks))
      elif parts.len > 0 and parts[0] == "extends":
        discard
      else:
        raise newException(ValueError, "unsupported template tag: " & node.value)

proc collectBlocks(nodes: seq[DtlNode], blocks: var Table[string, seq[DtlNode]]) =
  for node in nodes:
    if node.kind == "block" and node.value notin blocks: blocks[node.value] = node.body
    collectBlocks(node.body, blocks)
    collectBlocks(node.alternate, blocks)

proc renderFile(name: string, context: JsonNode, templates: Table[string, string], inherited: Table[string, seq[DtlNode]]): string {.raises: [CatchableError].} =
  if name.isAbsolute or ".." in name.split({'/', '\\'}):
    raise newException(ValueError, "template name must be a relative path")
  let normalizedName = name.replace('\\', '/')
  if normalizedName notin templates:
    raise newException(IOError, "template not found: " & name)
  var pos = 0
  let nodes = parseNodes(tokenize(templates[normalizedName]), pos, [])
  var blocks = inherited
  collectBlocks(nodes, blocks)
  for node in nodes:
    if node.kind == "tag" and node.value.startsWith("extends "):
      let parent = node.value[8 .. ^1].strip().strip(chars = {'"', '\''})
      return renderFile(parent, context, templates, blocks)
  renderNodes(nodes, context, templates, blocks)

proc configuredTemplatePlugin(
    directories: seq[string], alias: string, isDefault: bool,
    embeddedTemplates: seq[(string, string)], staticInclude: bool
): Plugin =
  ## Creates the native Django Template Language backend with optional source embedding.
  ##
  ## Supports variable lookup and common filters, autoescaping, ``if`` and
  ## ``for`` (including ``empty``), ``include``, ``extends``, and ``block``.
  let cache = DtlSourceCache(templates: initTable[string, string]())
  for (name, source) in embeddedTemplates:
    cache.templates[name] = source
  let prepare: TemplatePrepareProc = proc(directories: seq[string]) =
    if staticInclude:
      return
    for directory in directories:
      if not dirExists(directory):
        raise newException(IOError, "template directory does not exist: " & directory)
      for path in walkDirRec(directory):
        if fileExists(path):
          let name = relativePath(path, directory).replace('\\', '/')
          if name notin cache.templates:
            cache.templates[name] = readFile(path)
  let renderer: TemplateRenderProc = proc(
      templateName: string, context: JsonNode, directories: seq[string]
  ): string =
    renderFile(templateName, context, cache.templates, initTable[string, seq[DtlNode]]())
  templateBackendPlugin(alias, renderer, directories, isDefault, prepare = prepare)

proc resolveTemplateDirectory(directory, callDir: string): string {.compileTime.} =
  if isAbsolute(directory):
    if dirExists(directory): return directory
  else:
    let projectPath = getProjectPath()
    for candidate in [callDir / directory, projectPath / directory, parentDir(projectPath) / directory]:
      if isAbsolute(candidate) and dirExists(candidate): return candidate
  raise newException(ValueError, "template directory not found: " & directory)

macro templatePlugin*(
    directories: untyped = @["templates"],
    alias: static[string] = "django",
    isDefault: static[bool] = true,
    staticInclude: static[bool] = false,
): untyped =
  ## Installs the native Django Template Language backend.
  ##
  ## Set ``staticInclude`` to ``true`` to read and embed every file under the
  ## configured directories at compile time. Otherwise templates are loaded
  ## from disk when the plugin is installed.
  var embedded = newSeq[(string, string)]()
  var includedNames = initTable[string, bool]()
  if staticInclude:
    var directoryNodes: NimNode
    if directories.kind == nnkPrefix and $directories[0] == "@":
      directoryNodes = directories[1]
    else:
      directoryNodes = directories
    if directoryNodes.kind != nnkBracket:
      error("directories must be a literal list when staticInclude is true", directories)
    let callDir = parentDir(instantiationInfo(fullPaths = true).filename)
    for directoryNode in directoryNodes:
      if directoryNode.kind != nnkStrLit:
        error("template directory paths must be string literals with staticInclude", directoryNode)
      var absDir: string
      try:
        absDir = resolveTemplateDirectory(directoryNode.strVal, callDir)
        for path in walkDirRec(absDir):
          if fileExists(path):
            let name = relativePath(path, absDir).replace('\\', '/')
            if name notin includedNames:
              includedNames[name] = true
              embedded.add((name, staticRead(path)))
      except ValueError as exc:
        error(exc.msg, directoryNode)
  let sourceEntries = newLit(embedded)
  result = newCall(
    bindSym"configuredTemplatePlugin",
    directories,
    newLit(alias),
    newLit(isDefault),
    sourceEntries,
    newLit(staticInclude),
  )

