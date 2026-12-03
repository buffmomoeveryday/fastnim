## Run with: nim c -r --path:src examples/templates.nim
## Demonstrates the native Django Template Language backend.

import fastnim
import std/json

let app = initFastNim()
app.installPlugin(templatePlugin(directories = @["templates"], staticInclude = true))

app.get("/users"):
  render(request, "users.html", %*{"users": @["Ada", "Grace", "Linus"]})

let server = app.serve(port = 8091)
echo "Listening at http://127.0.0.1:8091/users"
waitFor server.join()
