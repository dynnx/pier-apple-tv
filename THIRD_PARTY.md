# Third-party code

| What | Where | License |
| --- | --- | --- |
| [Harbor](https://github.com/HarborCommunity/Harbor) | The app this is a port of: design, artwork, data files and behaviour | MIT |
| [Subling](https://github.com/dynnx/subling) | `HarborTV/Resources/Subling` | MIT |
| [Unicode CLDR/ICU](https://cldr.unicode.org) pinyin table, as Subling ships it | `HarborTV/Resources/Subling/pinyin-data.js` | Unicode License v3 |
| [MPVKit](https://github.com/mpvkit/MPVKit) 1.1.0, LGPL build | mpv, FFmpeg and the libraries they use, as separate frameworks in the app | LGPL, and each library's own |
| [Anime4K](https://github.com/bloc97/Anime4K), the medium and small kernels | `HarborTV/Resources/Shaders` | MIT |
| [librqbit](https://github.com/ikatson/rqbit) and other Rust crates, changed copies in places | Torrent playing: `PierTorrent.xcframework` | Apache-2.0, and each crate's own: [THIRD_PARTY_TORRENTS.txt](THIRD_PARTY_TORRENTS.txt) |
| [SponsorBlock](https://sponsor.ajay.app) data (queried live, never bundled) | `HarborTV/Services/Trailers/SponsorBlock.swift` | CC BY-NC-SA 4.0: free, non-commercial use only, credit to the SponsorBlock community |

The player's source code and build scripts are on [MPVKit's page](https://github.com/mpvkit/MPVKit) and in the
repositories it links to. To use your own build of it, change the package in `project.yml` and build the app again.

Names and logos of streaming services, channels and teams belong to their owners.
