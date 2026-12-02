# Cài đặt + sự cố vgo (Telex / VNI)

Bộ gõ chỉ chạy trên **Linux có fcitx5**. Bản build sẵn trong `bin/` làm trên
Ubuntu 24.04 (GNOME, fcitx5 5.1.7); máy khác thì build từ source (xem `HUONG-DAN.md`).

## 1. Bật fcitx5 (một lần)

Ubuntu mặc định dùng IBus, phải đổi sang fcitx5:

```sh
sudo apt install fcitx5 fcitx5-frontend-all fcitx5-config-qt im-config
im-config -n fcitx5
```

Rồi **đăng xuất / đăng nhập lại**. Kiểm tra:

```sh
echo $GTK_IM_MODULE $QT_IM_MODULE $XMODIFIERS   # phải ra: fcitx fcitx @im=fcitx
pgrep -a fcitx5                                 # phải thấy tiến trình fcitx5
```

## 2. Cài bộ gõ

Cách dễ nhất: thêm kho **oh-my-oops** (https://pkg.ohmyoops.org) một lần, sau đó vgo tự lên bản
mới cùng hệ thống (`pacman -Syu` / `apt upgrade` / `dnf upgrade`). Lệnh đầy đủ cũng có trên trang đó.

Arch / CachyOS / Manjaro:

```sh
curl -fsSLo /tmp/oh-my-oops.asc https://pkg.ohmyoops.org/oh-my-oops.asc
sudo pacman-key --add /tmp/oh-my-oops.asc
sudo pacman-key --lsign-key 5DEE788391B3A6F8A3F8116E6CD3C215BE89E1AE
printf '\n[oh-my-oops]\nServer = https://pkg.ohmyoops.org/arch/$arch\n' | sudo tee -a /etc/pacman.conf
sudo pacman -Sy fcitx5-vgo
fcitx5 -r -d
```

Ubuntu 24.04 / 26.04, Debian 13:

```sh
sudo install -d /etc/apt/keyrings
curl -fsSL https://pkg.ohmyoops.org/oh-my-oops.gpg | sudo tee /etc/apt/keyrings/oh-my-oops.gpg >/dev/null
echo "deb [signed-by=/etc/apt/keyrings/oh-my-oops.gpg] https://pkg.ohmyoops.org/apt $(. /etc/os-release; echo $VERSION_CODENAME) main" \
  | sudo tee /etc/apt/sources.list.d/oh-my-oops.list
sudo apt update && sudo apt install fcitx5-vgo
fcitx5 -r -d
```

Fedora 45:

```sh
sudo curl -fsSLo /etc/yum.repos.d/oh-my-oops.repo https://pkg.ohmyoops.org/rpm/oh-my-oops.repo
sudo dnf install fcitx5-vgo
fcitx5 -r -d
```

Kho ký bằng khoá GPG "oh-my-oops packages" (vân tay
`5DEE 7883 91B3 A6F8 A3F8 116E 6CD3 C215 BE89 E1AE`); kho bị sửa trái phép thì pacman/apt/dnf tự từ
chối. Muốn tải tay: gói của từng distro có ở trang
[Releases](https://github.com/oh-my-oops/vgo/releases) — mỗi distro một file riêng, không dùng chéo
được (vgo build theo đúng bản fcitx5 của distro đó). AUR (`paru -S fcitx5-vgo`): khi AUR mở lại
đăng ký tài khoản.

Distro khác: tải `fcitx5-vgo-X.Y.Z.tar.gz` ở trang Releases rồi build như mục 4. Có sẵn thư mục
`bin/` (bản build sẵn được gửi tay) thì:

```sh
./install.sh        # cài những gì có trong bin/ (hỏi mật khẩu sudo)
fcitx5 -r -d        # khởi động lại fcitx5
fcitx5-configtool   # Input Method -> bỏ tick "Only Show Current Language"
                    # -> tìm "vgo" -> thêm vào cột bên trái -> Apply
```

Chọn **Telex hay VNI**: fcitx5-configtool -> chọn "vgo" ở cột trái -> nút cấu hình (bánh
răng) -> "Kiểu gõ". Đổi xong có hiệu lực ngay, không cần khởi động lại. Nhãn trên khay:
`T` = Telex, `V` = VNI.

Chọn bộ gõ: bấm biểu tượng fcitx5 trên thanh hệ thống, hoặc dùng phím tắt — xem / đổi trong
fcitx5-configtool -> Global Options -> Hotkey ("Trigger Input Method" = bật/tắt,
"Enumerate Input Method" = chuyển giữa các bộ gõ đã thêm).
Gỡ: `./uninstall.sh` (chỉ gỡ bộ gõ của gói này).

### Tự học (lưu ở `~/.config/vgo/`, sửa tay được)

| Học gì | Khi nào | File |
|---|---|---|
| Lật Anh/Việt (Telex) | Esc khi đang gõ dở | `words.txt`, `vn-words.txt`, `bigram.txt` |
| Lật thô/Việt (VNI) | Esc khi đang gõ dở từ có số (`a4` -> `ã`). Đầu câu thì nhớ cả từ; có từ trước thì chỉ nhớ đúng cặp (`giấy a4`) | `vni-raw.txt`, `vni-vn.txt`, `vni-bigram.txt` |
| Riêng từng app | Esc như trên: app nhớ lựa chọn của nó, thắng lựa chọn chung | `apps/<tên app>.txt` |
| Lỗi gõ quen tay | Gõ ra chữ không phải tiếng Việt, xoá rồi gõ lại đúng. Đủ 2 lần thì tự sửa (Esc trên bản tự sửa = về đúng phím đã gõ) | Telex: `typos.txt`, VNI: `vni-typos.txt` (mỗi dòng 1 lần) |

Lựa chọn chung = lần Esc gần nhất ở bất kỳ app nào. Học sai: xoá dòng trong file rồi
`pkill -x fcitx5` (fcitx5 tự chạy lại) để nạp lại.

## 3. Sự cố thường gặp

| Triệu chứng | Nguyên nhân / cách xử |
|---|---|
| `install.sh` báo "khác bản fcitx5" | Máy khác bản Ubuntu/fcitx5 -> build từ source |
| Không thấy "vgo" trong fcitx5-configtool | Chưa `fcitx5 -r -d`; hoặc chưa bỏ tick "Only Show Current Language" |
| Gõ không ra gì ở mọi app | fcitx5 chưa phải bộ gõ hệ thống -> làm lại mục 1, nhớ đăng xuất |
| Gõ được ở app này, app kia không | App cài kiểu **snap / flatpak** chạy sandbox, chặn mọi bộ gõ (không phải lỗi vgo). Cài bản .deb / bản tải thẳng từ trang chủ |
| Chrome / VS Code / Slack có gạch chân dưới chữ đang gõ | Bình thường: app nền Chromium phải dùng chế độ preedit |
| Chữ bị lặp / nhân đôi ở một app lạ (`các` -> `caác`) | App đó xoá chữ lỗi -> thêm tên chương trình vào `isChromiumApp()` trong `fcitx5/*ime.cpp`, build lại |
| Đổi icon mà không thấy | `pkill -x fcitx5; fcitx5 -d` (`-r` không xả cache icon) |
| Muốn xem log | `fcitx5 -r --verbose '*=5'` chạy trong terminal (không `-d`), gõ thử, đọc log; Ctrl+C rồi `fcitx5 -d` để chạy lại bình thường |

## 4. Sửa code xong thì cài lại

```sh
make test                       # phải qua hết trước khi cài
cmake --build build
sudo cmake --install build
fcitx5 -r -d
```

## 5. Phát hành bản mới (người giữ repo)

```sh
scripts/release.sh --dry-run    # chạy thử: test, build gói Arch/deb/rpm, dựng thử kho, APK; không đăng gì
scripts/release.sh              # patch: 0.1.9 -> 0.1.10 (hoặc minor / major / v0.2.0)
```

Script tự: chạy test, tăng version (Android + PKGBUILD), commit + tag, đóng gói nguồn, build thử
gói AUR bằng `makepkg`, build gói Arch/`.deb`/`.rpm` trong container từng distro (Arch, Ubuntu 24.04/26.04,
Debian 13, Fedora 45) và cài thử từng gói, build APK, push, tạo GitHub Release (đính kèm hết, ghi chú
lấy từ mục `## vX.Y.Z` trong `CHANGELOG.md`), cập nhật kho chung https://pkg.ohmyoops.org (Cloudflare R2),
rồi gói AUR `fcitx5-vgo` (khi có tài khoản AUR; tạm thời chạy với `--no-aur`). Lỗi trước lúc push thì tự gỡ tag + commit phát hành.
Trong Claude Code: `/release`.

Người dùng được cập nhật thế nào:

- Arch/Ubuntu/Debian/Fedora: `pacman -Syu` / `apt upgrade` / `dnf upgrade` (kho oh-my-oops, mục 2).
- Android: mở cài đặt vgo -> thẻ "Cập nhật" tự kiểm tra (tối đa 1 lần/ngày) -> "Tải và cài".
  APK phải ký cùng một khoá với bản đang cài, nên chỉ build APK phát hành trên máy giữ khoá
  (hiện là `~/.android/debug.keystore` trên PC của Thăng).

Cần có trên máy phát hành (một lần):

- podman (hoặc docker) để build gói distro. Không có thì thêm `--no-distro`.
- Khoá GPG "oh-my-oops packages" ký kho, vân tay ở `packaging/repo/signing-key.fpr`. Chuyển sang máy khác:
  `gpg --export-secret-keys --armor <vân tay> > oh-my-oops-signing.asc`, mang qua rồi `gpg --import`.
- Khoá R2 (Object Read & Write, chỉ bucket `oh-my-oops-packages`) trong `~/.config/oh-my-oops/r2.env`
  (chmod 600, không commit): `R2_ACCESS_KEY_ID`, `R2_SECRET_ACCESS_KEY`, `R2_ENDPOINT`. Script tự đọc file này.
- `repo-add` (có sẵn trên Arch/CachyOS).

Đẩy lên AUR cần (một lần): tài khoản ở https://aur.archlinux.org, một SSH key dán vào
*My Account → SSH Public Key*, và trong `~/.ssh/config`:

```
Host aur.archlinux.org
  User aur
  IdentityFile ~/.ssh/aur
```

Chưa có quyền AUR thì thêm `--no-aur`.
