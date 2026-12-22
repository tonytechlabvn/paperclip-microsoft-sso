# Microsoft sign-in for self-hosted Paperclip

Adds a **Sign in with Microsoft** button (Microsoft Entra ID, single tenant) to a self-hosted [Paperclip](https://github.com/paperclipai/paperclip). Unofficial community work, not affiliated with Paperclip or Microsoft.

[Tiếng Việt](#tiếng-việt)

**This is not a Paperclip plugin.** Paperclip plugins may not change how people sign in, so this repository patches the official source and rebuilds the official Docker image. When Paperclip ships this itself, stop using it.

Built for Paperclip **v2026.1214.0** only. `build.sh` pins the version, commit and image digest.

## What you get

- Sign-in for people who already have a Paperclip account with the same email. Nobody is created automatically.
- Password sign-in keeps working.
- Only addresses of one domain, from one tenant, are accepted. Guests with other addresses are refused.
- After the first sign-in the account is tied to the Microsoft user, not to the email address.
- `add-user.sh`, which adds people while sign-up is closed.
- No change to the database schema, so you can go back to the official image at any time.

## Set up

You need Docker, about 6 GB of free memory for the build, and an administrator of your Microsoft tenant.

### 1. Register the app in Microsoft Entra

1. **App registrations > New registration**. Choose *Accounts in this organizational directory only*.
2. Add a **Web** redirect URI: `https://<your address>/api/auth/callback/entra`
3. **Certificates & secrets**: create a client secret. Note the day it expires; sign-in with Microsoft stops then.
4. **API permissions**: Microsoft Graph, delegated: `openid`, `email`, `profile`. Nothing else is needed.
5. **Token configuration > Add optional claim > ID > `email`**. Without it the token may carry no email.

### 2. Build the image

```bash
./build.sh
```

Run it on the machine that will use the image, because some files depend on the CPU type.

### 3. Start it

New installation: copy `env.example` to `.env`, fill it in, `chmod 600 .env`, then `docker compose up -d`. Put an https proxy in front of port 3100.

Existing installation: **back up the database and the data volume first**. Then use the new image and add the `PAPERCLIP_AUTH_*` lines of `compose.yml` to your own configuration.

### 4. Create the first account, then close sign-up

1. With `DISABLE_SIGN_UP=false`, create your own account with a password.
2. Set `DISABLE_SIGN_UP=true` and run `docker compose up -d` again.
3. Accounts made with a password have an unverified email and cannot use Microsoft yet. After making sure the account is really that person's:

   ```bash
   EMAIL_DOMAIN=contoso.com ./add-user.sh verify you@contoso.com
   ```

### 5. Add people

```bash
export EMAIL_DOMAIN=contoso.com
./add-user.sh --dry-run create an@contoso.com "An Nguyen" --company <company id> --role viewer
./add-user.sh create an@contoso.com "An Nguyen" --company <company id> --role viewer
```

Roles: `owner`, `admin`, `operator`, `viewer`. The script saves a database backup first, writes everything or nothing, and stops if the tables are not the ones it knows. Ask the person to sign in right away.

## Security

Entra does not send `email_verified`, so Paperclip would refuse every Microsoft account. This patch counts an email as verified only when all of these hold:

- the ID token is signed by Microsoft and meant for your app;
- both its issuer and its tenant id are your tenant;
- the address ends in exactly your domain.

**This means you trust your tenant administrators.** Someone who can change a user's email in Entra can sign in as a Paperclip account that has not used Microsoft yet.

Turning off a person in Entra stops new sign-ins. It does not end a Paperclip session that is already open, and it does not disable a Paperclip password.

Leave `PAPERCLIP_AUTH_OIDC_USERINFO_URL` unset: that path does not read the signed token.

## Test

```bash
./build.sh --check
```

Needs git, Node.js, pnpm and Docker. It applies the patches to an empty clone and runs the related Paperclip tests, including refused sign-ins with another tenant, issuer, audience, signature, nonce, state or domain. It also tests `add-user.sh` against a throwaway database.

## Go back

Use the official image again and remove the `PAPERCLIP_AUTH_OIDC_*` lines. People who have no password then cannot sign in, so keep at least one owner with a password.

## Upgrade Paperclip

Change `VERSION`, `COMMIT` and `DIGEST` in `build.sh` and the image name in `compose.yml`, then run `./build.sh --check`. If a patch no longer applies, check whether the pull request below was merged.

## Credits and licence

- `patches/0001-oidc-sign-in.patch` is the work of [@caniko](https://github.com/caniko), from [paperclipai/paperclip#18439](https://github.com/paperclipai/paperclip/pull/18439), without one file that only their CI uses. If you want this in Paperclip itself, support that pull request.
- `patches/0002-entra-tenant-email.patch`, the build and `add-user.sh` are by [TONYTECHLAB TECHNOLOGY SOLUTIONS COMPANY LIMITED](https://tonytechlab.com), tony.nguyen@tonytechlab.com.
- MIT, the same licence as Paperclip. See [LICENSE](LICENSE).

## Tiếng Việt

Thêm nút **đăng nhập Microsoft** (Entra ID, một tenant) cho Paperclip tự cài. Đây không phải plugin: Paperclip không cho plugin can thiệp đăng nhập, nên bộ này vá mã nguồn chính thức rồi dựng lại image Docker.

1. Tạo app trong Entra, loại một tenant. Redirect URI kiểu Web: `https://<địa chỉ của bạn>/api/auth/callback/entra`. Quyền `openid`, `email`, `profile`. Thêm optional claim `email` cho ID token.
2. Chạy `./build.sh` trên chính máy sẽ dùng image.
3. Chép `env.example` thành `.env`, điền vào, rồi `docker compose up -d`. Nếu đang có Paperclip, **sao lưu database và volume dữ liệu trước**.
4. Tạo tài khoản đầu tiên bằng mật khẩu, đặt `DISABLE_SIGN_UP=true`, chạy lại, rồi `./add-user.sh verify <email>`.
5. Thêm người bằng `./add-user.sh create ...` như ví dụ ở trên.

Không ai được tạo tài khoản tự động, và chỉ email đúng tên miền trong đúng tenant mới vào được. Hãy giữ ít nhất một tài khoản owner có mật khẩu.
