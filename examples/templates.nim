## Run with: nim c -r --path:src examples/templates.nim
## Demonstrates loading rows from SQLite and rendering them with the native
## Django Template Language backend.

import fastnim
import fastnim/orm

model User {.table: "users"}:
  name:
    CharField(maxLength: 120, minLength: 1)

let app = initFastNim()
app.installPlugin(templatePlugin(directories = @["templates"], staticInclude = true))

let database = waitFor openDatabase(":memory:")
waitFor database.execute(
  "CREATE TABLE users (id INTEGER PRIMARY KEY AUTOINCREMENT, name TEXT NOT NULL)"
)
for name in ["Ada", "Grace", "Linus"]:
  let user = User(name: name)
  waitFor user.save()

app.get("/users"):
  let usersQuerySet = await User.objects.orderBy("id").all()
  render(request, "users.html", (users: usersQuerySet))

let server = app.serve(port = 8091)
echo "Listening at http://127.0.0.1:8091/users"
try:
  waitFor server.join()
finally:
  waitFor app.stop server
  waitFor database.close()
