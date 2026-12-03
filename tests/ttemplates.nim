import std/[json, os]

import fastnim

type
  TemplateUser = object
    name: string
    email: string
  TypedPageContext = object
    user: TemplateUser
    entries: seq[TemplateUser]

let templateDir = getTempDir() / "fastnim-template-tests"
createDir(templateDir)
writeFile(templateDir / "hello.html", "<h1>{{ name }}</h1>")
writeFile(templateDir / "list.html", "{% for item in items %}<b>{{ item }}</b>{% empty %}none{% endfor %}")
writeFile(templateDir / "base.html", "<main>{% block body %}base{% endblock %}</main>")
writeFile(templateDir / "child.html", "{% extends \"base.html\" %}{% block body %}{{ body }}{% endblock %}")
writeFile(templateDir / "part.html", "<i>{{ value|upper }}</i>")
writeFile(templateDir / "include.html", "{% include \"part.html\" %}")
writeFile(templateDir / "branch.html", "{% if first %}first{% elif second %}second{% else %}other{% endif %}")
writeFile(templateDir / "missing.html", "{{ user.email }}")

block rendersDjangoTemplatesAndEscapesByDefault:
  let app = initFastNim(logs = false)
  app.installPlugin(templatePlugin(directories = @[templateDir]))
  app.get("/hello"):
    render(request, "hello.html", %*{"name": "<Ada & Bob>"})
  let response = app.handleSync(initRequest(HttpMethod.Get, "/hello"))
  doAssert response.status == 200
  doAssert response.headers["content-type"] == "text/html; charset=utf-8"
  doAssert response.body == "<h1>&lt;Ada &amp; Bob&gt;</h1>"

block supportsLoopsInheritanceAndIncludes:
  let app = initFastNim(logs = false)
  app.installPlugin(templatePlugin(directories = @[templateDir]))
  let req = initRequest(HttpMethod.Get, "/")
  var contextual = req
  contextual.context = app.context
  doAssert render(contextual, "list.html", %*{"items": @["a", "b"]}).body == "<b>a</b><b>b</b>"
  doAssert render(contextual, "list.html", %*{"items": []}).body == "none"
  doAssert render(contextual, "child.html", %*{"body": "child"}).body == "<main>child</main>"
  doAssert render(contextual, "include.html", %*{"value": "hello"}).body == "<i>HELLO</i>"
  doAssert render(contextual, "branch.html", %*{"first": false, "second": true}).body == "second"

block registersAndSelectsBackendAliases:
  let app = initFastNim(logs = false)
  app.installPlugin(templatePlugin(directories = @[templateDir]))
  app.installPlugin(templateBackendPlugin(
    "literal",
    proc(templateName: string, context: JsonNode, directories: seq[string]): string =
      "literal:" & templateName & ":" & context["value"].getStr(),
  ))
  var req = initRequest(HttpMethod.Get, "/")
  req.context = app.context
  let selected = render(req, "page", %*{"value": "ok"}, status = 202, `using` = "literal")
  doAssert selected.status == 202
  doAssert selected.body == "literal:page:ok"
  doAssertRaises ValueError:
    app.installPlugin(templateBackendPlugin(
      "literal",
      proc(templateName: string, context: JsonNode, directories: seq[string]): string = "duplicate",
    ))

block supportsNonDefaultEnginesWithoutChoosingOne:
  let app = initFastNim(logs = false)
  app.installPlugin(templateBackendPlugin(
    "literal",
    proc(templateName: string, context: JsonNode, directories: seq[string]): string = "ok",
  ))
  var req = initRequest(HttpMethod.Get, "/")
  req.context = app.context
  doAssertRaises ValueError:
    discard render(req, "page")
  doAssert render(req, "page", `using` = "literal").body == "ok"

block requiresAnInstalledBackend:
  let req = initRequest(HttpMethod.Get, "/")
  doAssertRaises ValueError:
    discard render(req, "hello.html")

block runtimeRenderRejectsUnknownJsonPaths:
  let app = initFastNim(logs = false)
  app.installPlugin(templatePlugin(directories = @[templateDir]))
  var req = initRequest(HttpMethod.Get, "/")
  req.context = app.context
  doAssertRaises ValueError:
    discard render(req, "missing.html", %*{"user": {"name": "Ada"}})

block embedsTemplatesAtCompileTime:
  let app = initFastNim(logs = false)
  app.installPlugin(templatePlugin(
    directories = @["fixtures/templates"], staticInclude = true
  ))
  var req = initRequest(HttpMethod.Get, "/")
  req.context = app.context
  let embeddedResponse = render(req, "embedded.html", %*{"name": "Nim"})
  doAssert embeddedResponse.body == "<p>embedded Nim</p>\n"
  let page = TypedPageContext(
    user: TemplateUser(name: "Ada", email: "ada@example.test"),
    entries: @[TemplateUser(name: "Grace", email: "grace@example.test")],
  )
  doAssert renderTyped(req, "typed.html", page).body ==
    "<h1>Ada</h1><i>grace@example.test</i>\n"

removeDir(templateDir)
