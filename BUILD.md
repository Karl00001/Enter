# Build Enter for macOS

Use a Mac with Apple silicon and the Xcode Command Line Tools installed. The first build needs Git and internet access to fetch [SwiftMath 1.8.1](https://github.com/mgriebling/SwiftMath/tree/1.8.1). The build checks the commit pinned in `src/math.sh`. Math rendering runs offline. Run the following command from the repository root.

```sh
bash src/universal.sh
```

The script creates `Enter.app` in the repository root. The universal binary runs on Apple silicon and Intel Macs with macOS 14 or later. The script applies an ad hoc signature and does not submit the app to Apple for notarization.

## Test the interface

The test build also requires Python 3. From the repository root, run the following commands.

```sh
bash src/build.sh --test
cd build
./Check "$(mktemp -d)/Enter" --test-syntax
./Check "$(mktemp -d)/Enter" --test-focus
```

Each test opens a separate window with a temporary notebook and saves comparison images in the temporary directory.
