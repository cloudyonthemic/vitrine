# Contributing

Thank you for wanting to help. Bug reports are as welcome as code, above all from real cameras, microphones and iPhones, which
haven't been tried much yet.

[Build it yourself](docs/build.md) explains how to build and test Vitrine, and [How it works](docs/architecture.md) where things are.
For anything larger than a fix, open an issue first so that we can agree on it.

- Rules about editing belong in `core/`, with a test.
- The interface is smoked glass in greys and black. Use `pane` for a panel, `floating` for one that lies over other content, and
  `light` and `shade` for everything on them, all in `app/look.blood`. White means on, and red means recording or cut.
- Say what a thing does in plain words, in the interface and in comments.
- Don't copy code from recorders whose licence isn't compatible with MIT.

The icon is `assets/AppIcon.icon`, an Icon Composer document. The glass V in it, the welcome page and the person in the sample are rendered in Blender by the scripts in `assets/brand`.
