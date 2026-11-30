# bird_passkeys

Creates and uses passkeys for websites through the platform's credential
service, for an app that is a web browser.

## Android

Uses Credential Manager (`androidx.credentials`) on Android 14 and later, and
names the website as the request's origin. That takes the
`CREDENTIAL_MANAGER_SET_ORIGIN` permission, which this package declares, and
each password manager decides which browsers it believes:

- Google Password Manager answers only browsers on its list of privileged apps.
  Apply with the [request form](https://developer.android.com/identity/sign-in/privileged-apps),
  which needs the release signing certificate's SHA-256 fingerprint.
- Other password managers have rules of their own. Some let their user trust a
  browser.

## Other platforms

There is no native code for them. On macOS, Ladybird has passkeys of its own,
security keys and phones; the system's iCloud passkeys need an entitlement that
Apple grants on request.
