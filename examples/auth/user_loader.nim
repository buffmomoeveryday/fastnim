## Run with: nim c -r --path:src examples/auth/user_loader.nim
##
## A model-agnostic user loader. Replace the table lookup with an ORM or an
## external identity service; the auth plugin and route protection stay the same.

import std/[json, tables]

import chronos

import fastnim
import fastnim/plugins/auth

const DemoSecret = "user-loader-demo-secret-change-me-32-bytes!!"
const DemoUsers = {"ada": "ada@example.com"}.toTable

let userLoader: AuthUserLoader = proc(
    request: Request, identity: AuthIdentity
): Future[AuthIdentity] {.closure, async: (raises: [CatchableError]).} =
  discard request
  let email = DemoUsers.getOrDefault(identity.subject)
  if email.len == 0:
    return nil
  identity.claims["email"] = %email
  identity

let app = initFastNim()
app.installPlugin(
  authPlugin(
    initAuthOptions(
      schemes = {AuthScheme.Jwt},
      jwtSecrets = @[DemoSecret],
      userLoader = userLoader,
    )
  )
)

app.get("/me"):
  json %*{
    "id": request.authSubject(),
    "email": request.authClaims()["email"],
  }

let token = issueJwtHs256("ada", DemoSecret)
echo "Use Authorization: Bearer " & token
let server = app.serve(port = 8104)
waitFor server.join()
