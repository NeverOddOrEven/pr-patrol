# PR Patrol

A macOS app for running AI reviews of GitHub pull requests. It is being built in phases; see `SPEC.md`.

## Building

Requires macOS 26 or later with a matching Xcode, plus Xcode's Metal Toolchain component (about 840 MB, once per machine), which the terminal library needs:

```sh
xcodebuild -downloadComponent MetalToolchain
```

Then:

```sh
make build     # build/PRPatrol.app
make test
make run
make install   # copies the app to ~/Applications
```

To try it without touching `~/PRPatrol`:

```sh
open build/PRPatrol.app --args -prpatrolHome /path/to/scratch/home
```

### Signing certificate (optional)

Without a certificate the app is signed ad-hoc, and its identity changes on every build, so macOS may ask for Keychain access again. To avoid that, create a certificate once per machine:

1. Open Keychain Access, then **Keychain Access → Certificate Assistant → Create a Certificate…**
2. Name it `PRPatrol Dev`, with identity type **Self-Signed Root** and certificate type **Code Signing**.
3. Open the new certificate, expand **Trust**, and set **Code Signing** to **Always Trust**.
4. Run `security find-identity -v -p codesigning` and check that `PRPatrol Dev` is listed.

## Configuration

Settings live in `config.yaml` in the PR Patrol home (default `~/PRPatrol`). The file written on first launch is commented. Changes are picked up while the app runs. Unknown keys are reported as errors, and the app keeps using the last valid settings.
