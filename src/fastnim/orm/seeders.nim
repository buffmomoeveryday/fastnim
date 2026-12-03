## Composable async database seeders.
##
## Seeders are ordinary Nim procedures. Projects can use any data-generation
## library they choose (including Faker) without making it a FastNim dependency.

import chronos
import ./sqlite

type
  SeederAction* = proc(db: Database): Future[void] {.closure, raises: [Exception].}
    ## Async action that inserts data using the supplied database.
  Seeder* = object
    ## A named, async database seeder.
    name*: string
    action*: SeederAction

proc seeder*(name: string, action: SeederAction): Seeder =
  ## Creates a named seeder from an async procedure.
  Seeder(name: name, action: action)

proc runSeeders*(db: Database, seeders: seq[Seeder], name = ""): Future[seq[string]] {.async: (raises: [Exception]).} =
  ## Runs all seeders in order, or just the seeder matching ``name``.
  ## Returns the names that ran. Raises ``ValueError`` for invalid or unknown
  ## names and propagates errors from a seeder without running later seeders.
  if db.isNil:
    raise newException(ValueError, "cannot run seeders without a database")
  if name.len > 0:
    var found = false
    for item in seeders:
      if item.name == name:
        found = true
        if item.action.isNil:
          raise newException(ValueError, "seeder '" & name & "' has no action")
        {.cast(gcsafe).}:
          await item.action(db)
        return @[item.name]
    if not found:
      raise newException(ValueError, "unknown seeder '" & name & "'")
  for item in seeders:
    if item.name.len == 0:
      raise newException(ValueError, "seeder names cannot be empty")
    if item.action.isNil:
      raise newException(ValueError, "seeder '" & item.name & "' has no action")
    {.cast(gcsafe).}:
      await item.action(db)
    result.add item.name
