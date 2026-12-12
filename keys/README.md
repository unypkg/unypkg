# unypkg Pinned Signing Public Keys

Place the Minisign (`rsign2`) public keys here:

- `current.pub` — Active release signing public key.
- `next.pub` — Next public key for seamless key rotation.

Both `inst` and `unyp uu` (`update_unypkg`) install `*.pub` from this directory into `/uny/etc/unypkg/keys/`.
Generate keypairs in CI/offline using:

```sh
rsign generate --unencrypted -p current.pub -s current.key -c "unypkg-current"
rsign generate --unencrypted -p next.pub -s next.key -c "unypkg-next"
```
