# Package-owned dependency resolution, including staged builder projects.
import std/[os, strutils]
let packages = getHomeDir() / ".nimble" / "pkgs2"
if dirExists(packages):
  for kind, path in walkDir(packages):
    let name = path.extractFilename()
    if name.startsWith("natsnim-"):
      switch("path", path / "src")
let root = getEnv("NIF_ROOT", getHomeDir() / "git" / "nifflerprod")
switch("path", root / "sdk")
