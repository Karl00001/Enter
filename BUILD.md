# Build Enter for macOS

Use a Mac with Apple silicon and the Xcode Command Line Tools installed. Run the following command from the repository root.

```sh
bash src/universal.sh
```

The script creates `Enter.app` in the repository root. The universal binary runs on Apple silicon and Intel Macs with macOS 14 or later. The script applies an ad hoc signature and does not submit the app to Apple for notarization.

## Test Focus Mode

The test build also requires Python 3. From the repository root, run the following commands.

```sh
bash src/build.sh --test
cd build
./Check "$(mktemp -d)/Enter" --test-focus
```

The test opens a separate window with a temporary notebook and saves comparison images in the temporary directory.
