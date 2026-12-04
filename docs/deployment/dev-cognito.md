# Dev identity provider (Amazon Cognito)

Amazon Cognito user pool and app client that issue the access tokens
media-api accepts. Defined in
`infrastructure/terraform/environments/dev/cognito.tf`.

## What it creates

| Resource | Name | Purpose |
|---|---|---|
| User pool | `media-ops-platform-dev` (tier `LITE`) | User directory and token issuer for dev |
| App client | `media-api-dev` | Public client (no secret) used to sign in and obtain tokens |

There is no domain, hosted UI, OAuth flow, resource server, custom scope,
identity pool or Lambda trigger. Emails (invitations, verification codes) use
the Cognito default sender, which has a low daily sending limit; that is
enough for dev.

## Pool settings

- **Usernames:** email addresses, **case-insensitive**. `Alice@example.com`
  and `alice@example.com` are the same user. This setting is immutable;
  changing it replaces the pool (see [Deletion protection](#deletion-protection)).
- **Email** is verified automatically and is the only account recovery
  method.
- **No self sign-up:** only administrators create users.
- **Passwords:** at least 12 characters, with lowercase, uppercase, number
  and symbol. Temporary passwords from an invitation expire after 3 days.
- **MFA:** `OPTIONAL`, with authenticator-app TOTP only (no SMS). Each user
  decides whether to enroll; see [MFA](#mfa).

## App client and tokens

| Setting | Value |
|---|---|
| Client secret | none (public client); never output |
| Auth flows | `ALLOW_USER_SRP_AUTH`, `ALLOW_USER_PASSWORD_AUTH`, `ALLOW_REFRESH_TOKEN_AUTH` |
| User-existence errors | hidden (`prevent_user_existence_errors = ENABLED`) |
| Token revocation | enabled |
| OAuth | disabled |
| Access token / ID token lifetime | 60 minutes |
| Refresh token lifetime | 30 days |
| Readable attributes | `email`, `email_verified` |
| Writable attributes (by the user) | `name` only |

Users can't change their own email. Administrators can, with
`admin-update-user-attributes`.

## media-api configuration

media-api accepts Cognito **access tokens** and rejects ID tokens. The ECS
task definition sets these automatically ([dev-api.md](dev-api.md)); for
other runs, configure it from the Terraform outputs in
`infrastructure/terraform/environments/dev`:

| Variable | Value |
|---|---|
| `JWT_ISSUER` | `terraform output -raw cognito_issuer`, which is `https://cognito-idp.<aws_region>.amazonaws.com/<user pool ID>` |
| `JWT_JWKS_URL` | `terraform output -raw cognito_jwks_url`, which is the issuer followed by `/.well-known/jwks.json` |
| `JWT_AUDIENCE` | `terraform output -raw cognito_app_client_id` |
| `JWT_AUDIENCE_CLAIM` | `client_id` |
| `JWT_ALLOWED_ALGORITHMS` | default (`RS256`) |

With `JWT_AUDIENCE_CLAIM=client_id`, a token is accepted only if it has
`token_use = access` and a `client_id` equal to `JWT_AUDIENCE`.

The pool ID, ARN and client ID are identifiers, not secrets. The issuer and
JWKS URL are public.

## Prerequisites

- The pool and client are applied with Terraform.
- The Terraform identity has Cognito permissions to manage the pool and
  client. They come from a separate, administrator-managed IAM policy
  (`MediaOpsDevCognitoDeploy`), not from this repository.
- An operator identity needs the Cognito admin permissions used below
  (`admin-create-user`, `admin-get-user`, `admin-update-user-attributes`,
  `admin-user-global-sign-out`, `admin-disable-user`). These are separate
  from the Terraform identity's permissions, managed outside this repository
  and not documented here.

## Create a user

Users are created by an administrator; Cognito emails them a temporary
password.

```bash
POOL_ID="$(terraform -chdir=infrastructure/terraform/environments/dev output -raw cognito_user_pool_id)"

aws cognito-idp admin-create-user \
  --region eu-central-1 \
  --user-pool-id "$POOL_ID" \
  --username "<email>" \
  --user-attributes Name=email,Value="<email>" Name=email_verified,Value=true \
  --desired-delivery-mediums EMAIL
```

Get the user's `sub`, needed for [database registration](#register-the-user-in-the-media-api-database):

```bash
aws cognito-idp admin-get-user --region eu-central-1 --user-pool-id "$POOL_ID" \
  --username "<email>" --query "UserAttributes[?Name=='sub'].Value" --output text
```

Don't set passwords with `admin-set-user-password`: the password would
appear in the command line and the shell history.

## CLI testing (USER_PASSWORD_AUTH)

`ALLOW_USER_PASSWORD_AUTH` exists so you can test with the AWS CLI. Two
risks apply:

- **The password is a command-line argument.** It can end up in shell
  history and is visible in the process list while the command runs. Use a
  test user, read the password without echo, and disable history for the
  session.
- **The response contains tokens.** By default the CLI prints the access,
  ID and refresh tokens to the terminal. Anyone who sees them can use them
  until they expire. The refresh token lasts 30 days. Capture only the access
  token into a variable, never paste tokens into tickets or chat, and revoke
  the refresh token when done.

```bash
CLIENT_ID="$(terraform -chdir=infrastructure/terraform/environments/dev output -raw cognito_app_client_id)"
set +o history                      # bash; skip saving the following lines
read -r -s -p "Password: " PW; echo

ACCESS_TOKEN="$(aws cognito-idp initiate-auth --region eu-central-1 \
  --client-id "$CLIENT_ID" --auth-flow USER_PASSWORD_AUTH \
  --auth-parameters USERNAME="<email>",PASSWORD="$PW" \
  --query 'AuthenticationResult.AccessToken' --output text)"
unset PW
set -o history
```

- **First sign-in:** `initiate-auth` returns a `NEW_PASSWORD_REQUIRED`
  challenge instead of tokens. Answer it with `respond-to-auth-challenge`,
  which also puts the new password on the command line, or sign in once
  through an SRP client.
- **With MFA enrolled:** the response is a `SOFTWARE_TOKEN_MFA` challenge;
  answer it with `respond-to-auth-challenge` and the current TOTP code.
- **Ending a session:** to end all sessions for a user, run
  `aws cognito-idp admin-user-global-sign-out --user-pool-id "$POOL_ID" --username "<email>"`.
  This revokes their refresh tokens. Access tokens already issued stay valid
  until they expire, after at most 60 minutes.

## MFA

MFA is optional and uses authenticator apps (TOTP). A signed-in user
enrolls by:

1. `associate-software-token` with their access token, then adding the
   returned secret to an authenticator app. **The secret is shown once; treat
   it like a password.**
2. `verify-software-token` with a code from the app.
3. `set-user-mfa-preference --software-token-mfa-settings Enabled=true,PreferredMfa=true`.

From then on, sign-in asks for a TOTP code.

## Register the user in the media-api database

The API authorizes only users that exist in its `users` table. Its `id`
column must be the Cognito `sub`, not the email. A valid token for an
unregistered user is authenticated but not authorized: `/v1/me` reports
`registered: false`, and media access is denied.

Register users with the one-off `media-api-register-user` ECS task, which
connects as `media_api_migrator` (the table owner; never the app role or the
RDS master user) from inside the VPC. RDS is private, with no bastion host.

```bash
infrastructure/scripts/run-register-user.sh --sub "<cognito sub>" --email "<email>"
```

It inserts only new users and never changes an existing row. Runbook:
[dev-register-user.md](dev-register-user.md).

To block a user without deleting their data:

```sql
UPDATE users SET disabled = true, updated_at = now() WHERE id = :'sub';
```

Also disable or delete the Cognito user (`admin-disable-user`) so they can't
get new tokens.

## Deletion protection

The pool has `deletion_protection = "ACTIVE"`, and the provider does not
switch it off before deleting. To destroy or replace the pool:

1. Change it to `"INACTIVE"` in `cognito.tf` and apply.
2. Then destroy, or apply the replacement.

Some changes replace the pool and give every user a new `sub`. One example
is username case sensitivity. After such a change:

- Recreate the users in Cognito.
- Update their `users.id` rows; existing media ownership and grants point to
  the old `sub`.
- Update the media-api `JWT_ISSUER`, `JWT_JWKS_URL` and `JWT_AUDIENCE`.

Treat replacement as a migration, not routine.
