import fastnim

type
  User = object
    name: string
  PageContext = object
    user: User

let app = initFastNim(logs = false)
app.installPlugin(templatePlugin(
  directories = @["../fixtures/templates"], staticInclude = true
))
app.get("/"):
  renderTyped(request, "unknown-field.html", PageContext(user: User(name: "Ada")))
