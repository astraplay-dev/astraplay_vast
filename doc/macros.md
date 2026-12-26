# Macros

`[CACHEBUSTING]`, `[TIMESTAMP]`, `[CONTENTPLAYHEAD]`, `[ADPLAYHEAD]`,
`[ERRORCODE]` and `[ASSETURI]` are replaced, also when written as `%5B...%5D`.
So are the VMAP macros `[ERROR_CODE]` and `[ERROR_MESSAGE]`.
Each value is percent-encoded. One of these without a value is `-1`, which
VAST reads as unknown. That is also so for `[CONTENTPLAYHEAD]` when your
callback fails.

Other `[...]` macros stay as written. In a `%%NAME%%` macro of another vendor,
the percent signs are written as `%25`, so that the server gets it as written.
Only names made of capital letters, digits and `_` are protected. A token with
lowercase letters is left as it is, and the request may damage it.

The tracker and the resolver do this for the URLs they request. For a URL that
you request yourself, such as a media file, a click through page or a VMAP ad
tag, call `replaceMacros`.
