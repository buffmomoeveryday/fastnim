import std/[os, osproc, strutils, unittest]

let projectDir = currentSourcePath().parentDir.parentDir
let sourceDir = projectDir / "src"
let fixtureDir = projectDir / "tests" / "compile_fail"
let cacheDir = getTempDir() / "fastnim_template_compile_fail"

suite "template compile-time type validation":
  test "rejects unknown nested context fields":
    let command =
      quoteShell(getCurrentCompilerExe()) & " check --hints:off --nimcache:" &
      quoteShell(cacheDir) & " --path:" & quoteShell(sourceDir) & " " &
      quoteShell(fixtureDir / "ttemplate_unknown_field.nim")
    let (output, exitCode) = execCmdEx(command)
    check exitCode != 0
    check "references unknown context field `user.email`" in output
