## Structured JSON API project scaffolding for ``fastnim init --template:api``.

import std/os

import ./auth

proc writeApiFile(path, content: string) =
  createDir(path.parentDir())
  writeFile(path, content)

proc projectNimble(name: string): string =
  """# Package

version = "0.1.0"
author = "you"
description = """" & name &
    """ - FastNim application"
license = "MIT"
srcDir = "src"
bin = @["""" & name & """"]
binDir = "."

# Dependencies

requires "nim >= 2.2.12"
requires "chronos >= 4.0.0"
requires "fastnim >= 1.0.0"

# Database tasks

task bootstrap, "Generate and apply migrations for first-time setup":
  exec "fastnim makemigrations"
  exec "fastnim migrate"

task makemigrations, "Generate migrations from the current models":
  exec "fastnim makemigrations"

task migrate, "Apply pending database migrations":
  exec "fastnim migrate"

task seed, "Run database seeders":
  exec "fastnim seed"
"""

proc settingsSource(name: string): string =
  """## Settings selected for the current runtime environment.

import std/[os, strutils]
import ./project_settings
import ./settings/[dev, prod]

export project_settings

proc loadSettings*(): ProjectSettings =
  ## Loads development or production defaults, with deployment environment overrides.
  let selected = getEnv("FASTNIM_ENV", "dev").toLowerAscii()
  case selected
  of "dev", "development": result = dev.developmentSettings()
  of "prod", "production": result = prod.productionSettings()
  else:
    raise newException(ValueError, "FASTNIM_ENV must be dev or prod")

  result.databasePath = getEnv("DATABASE_PATH", result.databasePath)
  result.host = getEnv("HOST", result.host)
  let configuredPort = getEnv("PORT")
  if configuredPort.len > 0:
    let parsedPort = parseInt(configuredPort)
    if parsedPort < 1 or parsedPort > 65535:
      raise newException(ValueError, "PORT must be between 1 and 65535")
    result.port = uint16(parsedPort)
"""

proc projectSettingsSource(): string =
  """## Shared project settings type.

import fastnim

type ProjectSettings* = object ## Typed configuration shared by the app and CLI.
  appName*: string ## Project name.
  environment*: string ## Selected environment name.
  databasePath*: string ## SQLite database file.
  migrationsDir*: string ## Compiled migration module directory.
  host*: string ## HTTP listen address.
  port*: uint16 ## HTTP listen port.
  logs*: bool ## Enables FastNim application logs.
  requestLimits*: RequestLimits ## HTTP and streaming resource limits.
  openApi*: OpenApiSettings ## OpenAPI document and UI settings.
"""

proc devSettingsSource(name: string): string =
  """## Development defaults.

import ../project_settings
import fastnim

proc developmentSettings*(): ProjectSettings =
  ProjectSettings(
    appName: """" & name & """",
    environment: "development",
    databasePath: "database.db",
    migrationsDir: "src/migrations",
    host: "127.0.0.1",
    port: 8000,
    logs: true,
    requestLimits: initRequestLimits(),
    openApi: initOpenApiSettings(title = """" & name & """"),
  )
"""

proc prodSettingsSource(name: string): string =
  """## Production defaults.

import ../project_settings
import fastnim

proc productionSettings*(): ProjectSettings =
  ProjectSettings(
    appName: """" & name & """",
    environment: "production",
    databasePath: "database.db",
    migrationsDir: "src/migrations",
    host: "0.0.0.0",
    port: 8000,
    logs: true,
    requestLimits: initRequestLimits(),
    openApi: initOpenApiSettings(title = """" & name & """"),
  )
"""

proc manageSource(): string =
  """## Project management entrypoint used by the ``fastnim`` CLI.

import fastnim/orm
import settings
import models/index
import migrations/all
import seeders/all as project_seeders

when isMainModule:
  let config = loadSettings()
  quit runCli(
    defaultDbPath = config.databasePath,
    defaultMigrationsDir = config.migrationsDir,
    seeders = project_seeders.seeders(),
  )
"""

proc seedersSource(): string =
  """## Project seeders. Add seeder actions here and return them in order.

import fastnim/orm

proc seeders*(): seq[Seeder] =
  ## Returns the seeders available to `fastnim seed`.
  @[]
"""

proc modelSource(): string =
  """## Author database model.

import fastnim/orm

model Author:
  name:
    CharField(maxLength: 120, minLength: 1, unique: true)
"""

proc modelIndexSource(): string =
  """## Public model namespace. Import every model here so migrations see it.

import ./author

export author
"""

proc serviceSource(): string =
  """## Database operations for authors.

import fastnim/orm
import ../models/author

proc listAuthors*(): Future[seq[Author]] {.async.} =
  ## Returns all authors ordered by name.
  await Author.objects.orderBy("name").all()

proc createAuthor*(author: Author): Future[Author] {.async.} =
  ## Validates and stores an author supplied by the request body.
  await author.save()
  author
"""

proc routerSource(): string =
  """## Author JSON endpoints.

import fastnim
import fastnim/orm
import ../models/author
import ../services/authors_service

let authorRouter* = initRouter(prefix = "/authors", tags = @["authors"])

authorRouter.get("/", responses = @[(200, seq[Author])]):
  ok await listAuthors()

authorRouter.post("/", body = Author.ignore(id), responses = @[(201, Author)]):
  created await createAuthor(body)
"""

proc applicationSource(name: string, auth: bool, ssr = false): string =
  let authImports = if auth: "import auth\nimport routers/auth as auth_routes\n" else: ""
  let routeImports = if ssr: "import routers/pages\n" else: "import routers/authors\n"
  let routeSetup =
    if ssr:
      "result.installPlugin(htmxPlugin())\nresult.addRouter(pageRouter)\n"
    else:
      "result.addRouter(authorRouter, prefix = \"/api\")\n"
  let authSetup =
    if auth:
      "result.installPlugin(authentication())\nresult.addRouter(auth_routes.authRouter" &
        (if ssr: ")\n" else: ", prefix = \"/api\")\n")
    else:
      ""
  """## Application assembly for """ & name & """.

import fastnim
import fastnim/orm

import settings
""" & authImports & routeImports & """

proc newApp*(): Application =
  ## Builds the application from the project's selected settings.
  let config = loadSettings()
  result = initFastNim(
    logs = config.logs,
    openApi = config.openApi,
    limits = config.requestLimits,
  )
""" & (if ssr: "result.installPlugin(htmxPlugin())\n" else: "") & authSetup & routeSetup & """

  proc openApp(ctx: Context) =
    let database = waitFor openDatabase(config.databasePath)
    ctx.setContext("database", database)

  proc closeApp(ctx: Context) =
    waitFor ctx.get("database", Database).close()

  result.onLoad openApp
  result.onUnload closeApp
"""

proc mainSource(name: string): string =
  """## """ & name & """ application entrypoint.

import chronos
import fastnim
import settings
import application

when isMainModule:
  let config = loadSettings()
  let server = newApp().serve(address = config.host, port = config.port)
  echo "Listening at http://" & config.host & ":" & $config.port
  waitFor server.join()
"""

proc authRoutesSource(): string =
  """## JWT login route.

import fastnim
import ../auth

let authRouter* = initRouter(prefix = "/auth", tags = @["auth"])

authRouter.post(
  "/login", body = LoginInput,
  responses = @[(200, TokenOutput), (401, ApiError)],
):
  if not credentialsValid(body):
    unauthorized initApiError("invalid_credentials", "invalid credentials")
  else:
    ok issueToken(body.username)
"""

proc testSource(name: string): string =
  """import std/unittest

import fastnim
import routers/authors

suite """" & name & """ routes":
  test "author router is mountable":
    let app = initFastNim(logs = false)
    app.addRouter(authorRouter, prefix = "/api")
    check app != nil
"""

proc readmeSource(name, templateName: string, auth: bool): string =
  let authDocs =
    if auth:
      """

## Authentication

The API starter uses bearer JWTs. Replace the demo credentials and set a
strong `JWT_SECRET` before deployment.
"""
    else:
      ""
  """# """ & name & """

FastNim """ & templateName & """ project with explicit database migrations.

```sh
nimble setup
nimble bootstrap
nimble run
```

`makemigrations` only writes migration modules. The server never applies them
automatically; run `nimble migrate` during deployment before starting it.
Add async seeders to `src/seeders/all.nim` and run them with `nimble seed`.

`FASTNIM_ENV=prod` selects production defaults; it defaults to development.
`DATABASE_PATH`, `HOST`, and `PORT` override the selected environment's values.

- Settings: `src/settings.nim`
- Environment defaults: `src/settings/dev.nim` and `src/settings/prod.nim`
- App bootstrap: `src/application.nim`
- Models: `src/models/`
- Routers: `src/routers/`
- Services: `src/services/`
- Migrations: `src/migrations/`
- Seeders: `src/seeders/`
""" & authDocs

proc scaffoldStructuredProject*(dir, name: string, auth = false, ssr = false) =
  ## Writes the common settings, ORM, management, and application structure.
  writeApiFile(dir / name & ".nimble", projectNimble(name))
  writeApiFile(dir / "config.nims", "switch(\"path\", \"src\")\n")
  writeApiFile(dir / ".gitignore", "database.db*\n/.fastnim/\n/" & name & "\n")
  writeApiFile(dir / "src" / "settings.nim", settingsSource(name))
  writeApiFile(dir / "src" / "project_settings.nim", projectSettingsSource())
  writeApiFile(dir / "src" / "settings" / "dev.nim", devSettingsSource(name))
  writeApiFile(dir / "src" / "settings" / "prod.nim", prodSettingsSource(name))
  if not ssr:
    writeApiFile(dir / "src" / "application.nim", applicationSource(name, auth))
  writeApiFile(dir / "src" / "manage.nim", manageSource())
  writeApiFile(
    dir / "src" / "migrations" / "all.nim", "## Compiled migrations.\n\ndiscard\n"
  )
  writeApiFile(dir / "src" / "seeders" / "all.nim", seedersSource())
  writeApiFile(dir / "src" / "models" / "author.nim", modelSource())
  writeApiFile(dir / "src" / "models" / "index.nim", modelIndexSource())
  createDir(dir / "src" / "services")
  createDir(dir / "src" / "routers")
  createDir(dir / "src" / "templates")
  if not ssr:
    writeApiFile(dir / "src" / "services" / "authors_service.nim", serviceSource())
    writeApiFile(dir / "src" / "routers" / "authors.nim", routerSource())
    writeApiFile(dir / "src" / name & ".nim", mainSource(name))
  if auth:
    writeApiFile(
      dir / "src" / "auth.nim", jwtAuthSource(["/api/*"], ["/api/auth/login"])
    )
    writeApiFile(dir / "src" / "routers" / "auth.nim", authRoutesSource())
  if not ssr:
    writeApiFile(dir / "tests" / "test_app.nim", testSource(name))
  writeApiFile(
    dir / "README.md",
    readmeSource(name, if ssr: "SSR + HTMX" else: "JSON API", auth),
  )

proc scaffoldApi*(dir, name: string, auth = false) =
  ## Writes a structured JSON API project into ``dir``.
  scaffoldStructuredProject(dir, name, auth)
