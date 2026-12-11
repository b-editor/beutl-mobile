# Remote control vectors

Writes `ios/BeutlMobileTests/RemoteControl/remote-control-vectors.json`: keys, fingerprints, refused keys, and a
full handshake with fixed ephemeral keys and nonces followed by sealed frames in both directions, all produced by the
C# reference implementation in b-editor/beutl (`src/Beutl.RemoteControl`). `RemoteVectorTests` checks that the Swift
code gives the same bytes.

The program is named `Beutl.RemoteControl.Tests` so it can reach the library's internals (the library lets its test
project see them), and uses reflection for the transcript and key derivation, which have no seam for fixed values.
Nothing in b-editor/beutl changes.

To regenerate, from a b-editor/beutl checkout (a sparse worktree with `global.json`, the `Directory.*` files,
`native/SkiaSharp/` and `src/Beutl.RemoteControl/` is enough):

```sh
mkdir vectors && cp Program.cs Vectors.csproj vectors/   # from this folder
cd vectors
dotnet run -c Release -- "$(git rev-parse HEAD)" 2>/dev/null | sed -n '/^{/,$p' > remote-control-vectors.json
```

The keys and nonces are random on each run, so regenerating replaces every value. Do it only when the wire format
changes, together with the Swift code.
