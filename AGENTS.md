# Notes for coding agents

Fotochema Monochrome is a macOS photo editor for film scanned with a camera, negative or positive, and for digital pictures, both in monochrome and in color, in Zig with some Objective-C and Metal.

## Where to read

- [README.md](README.md): what the app is and how to install it.
- [docs/guide.md](docs/guide.md): what the app does, for the people who use it, on GitHub and as the app's help. Keep source files and internals out of it. A link to anything outside the guide but the web, or Markdown the converter doesn't know, fails the build; see [development.md](docs/development.md#the-user-guide-and-the-help).
- [docs/development.md](docs/development.md): building, where things are, adding a setting, driving the app by script.
- [docs/development.md, What has to stay in sync](docs/development.md#what-has-to-stay-in-sync): **read this before changing** the shader, anything that affects how a picture looks, keys, structs shared with C, or what is saved in files. The compiler doesn't catch most of it.
- [docs/development.md, Using the app from a coding agent](docs/development.md#using-the-app-from-a-coding-agent): the app as an MCP server. The quickest way to try something in it.
- [docs/pipeline_monochrome.md](docs/pipeline_monochrome.md) and [docs/pipeline_color.md](docs/pipeline_color.md): what runs on the CPU and the GPU, and what each change makes it do again. The one for colour also says which colour space the picture is in at each step.
- [docs/sidecar.md](docs/sidecar.md): the format of saved edits. **Read this before** renaming, removing, or changing the meaning of a setting, or changing a default.
- [docs/color-panel.md](docs/color-panel.md): what the DaVinci Resolve Micro Color Panel sends and understands.

## Before calling a change done

- `mise run test` and `zig fmt --check build.zig src`.
- If it can be seen, look at it with the MCP server `fotochema` (`open`, `run`, `look`), or with `--script … shot:out.png`. For anything that affects the picture, compare an export with the screen as well.
- Update the docs above if what they say has changed. A change to the guide is checked by `mise run build`.

## Take care

- In script runs, deleting uses the real Trash unless `trash:folder` comes first. Presets and thumbnails are only kept if `presets:` or `cache:` name a folder; use scratch ones.
- `save:` writes a `.fcm` file next to the RAW, and so does editing in the app itself. Try things on copies, not on the user's scans.
