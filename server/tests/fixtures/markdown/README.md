# Markdown round-trip fixtures

Every editor (server chunker, macOS, Android) must parse each `.md` file here into blocks and
serialize it back **byte-for-byte**. See `docs/CONTRACT.md` §3. Add a fixture whenever you fix a
parser bug.
