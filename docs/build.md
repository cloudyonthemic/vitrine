# Build it yourself

You need an Apple silicon Mac with macOS 26, **Xcode 26** or later, and [**Blood**](https://github.com/anomalyco/blood) 0.0.25, the language the app is written in:

```sh
curl -fsSL https://blood-lang.org/install.sh | sh -s -- --version 0.0.25
```

Then:

```sh
git clone https://github.com/cloudyonthemic/vitrine
cd vitrine
./build.sh          # makes build/Vitrine.app
```

If you have a free Apple Development certificate in Xcode, `build.sh` signs with it, and macOS remembers that you allowed screen recording from one build to the next. Without one, you have to allow it again each time.

## Test it

```sh
blood test                    # the rules, and the app driven by a pretend pointer
blood check                   # types and names
blood lint                    # style: seven "silent_catch" warnings are expected
```

To keep test recordings apart from your own, give the app another folder:

```sh
build/Vitrine.app/Contents/MacOS/vitrine --library /tmp/try
```

## Use the engine without the app

The engine records, draws and exports by itself. `./build.sh cli` makes `build/vt`:

```sh
export VITRINE_ART=$PWD/assets/art
build/vt sample /tmp/try camera
build/vt play /tmp/try/Sample.vitrine 5
build/vt render /tmp/try/Sample.vitrine /tmp/try/out.mp4 1080 60
```

## Draw every page

This draws the whole interface without opening a window, which is the quickest way to see a change to it:

```sh
blood run vitrine.shots.main -- /tmp/try /tmp/try/out
```

## Make a release

`./release.sh` makes `build/release/Vitrine.dmg` and its fingerprint.

## Change the site

The site is the front page in `site/` and these docs. This makes it in `build/site`:

```sh
pip install -r site/requirements.txt
python3 site/build.py
```

A push to `main` publishes it.
