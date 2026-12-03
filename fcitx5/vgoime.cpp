#include "vgoime.h"

#include <cctype>
#include <cstdlib>      // getenv
#include <fstream>
#include <filesystem>
#include <set>
#include <vector>
#include <algorithm>
#include <chrono>
#include <cstdio>

#include "learn.hpp"

#include <fcitx-config/iniparser.h>
#include <fcitx/addoninstance.h>
#include <fcitx-utils/key.h>
#include <fcitx-utils/keysym.h>
#include <fcitx-utils/utf8.h>
#include <fcitx/inputcontext.h>
#include <fcitx/inputpanel.h>
#include <fcitx/text.h>

using namespace fcitx;

namespace {

// Độ dài (byte) của 1 codepoint UTF-8 tính từ byte đầu.
int cpLen(unsigned char c) {
    if (c < 0x80) return 1;
    if ((c >> 5) == 0x6) return 2;
    if ((c >> 4) == 0xE) return 3;
    return 4;
}
int cpCount(const std::string &s) {
    int n = 0;
    for (size_t i = 0; i < s.size(); i += cpLen((unsigned char)s[i])) ++n;
    return n;
}
// Số codepoint trùng ở đầu giữa a và b; đặt offB = byte-offset tương ứng trong b.
int commonPrefixCp(const std::string &a, const std::string &b, size_t &offB) {
    size_t i = 0, j = 0;
    int cp = 0;
    while (i < a.size() && j < b.size()) {
        int la = cpLen((unsigned char)a[i]);
        int lb = cpLen((unsigned char)b[j]);
        if (la != lb || a.compare(i, la, b, j, lb) != 0) break;
        i += la;
        j += lb;
        ++cp;
    }
    offB = j;
    return cp;
}

// Thư mục cấu hình cá nhân: $XDG_CONFIG_HOME/vgo (mặc định ~/.config/vgo)
std::string cfgDir() {
    const char *xdg = getenv("XDG_CONFIG_HOME");
    if (xdg && *xdg) return std::string(xdg) + "/vgo";
    const char *home = getenv("HOME");
    return std::string(home ? home : "") + "/.config/vgo";
}
std::string userDictPath()   { return cfgDir() + "/words.txt"; }     // học: tiếng Anh
std::string userVNDictPath() { return cfgDir() + "/vn-words.txt"; }  // học: ép tiếng Việt
std::string userBigramPath() { return cfgDir() + "/bigram.txt"; }    // bigram cá nhân (sửa tay)
std::string userTypoPath()   { return cfgDir() + "/typos.txt"; }     // lỗi gõ riêng: "sai đúng"
std::string vniRawPath()     { return cfgDir() + "/vni-raw.txt"; }   // VNI Esc: giữ thô
std::string vniVNPath()      { return cfgDir() + "/vni-vn.txt"; }    // VNI Esc: ra Việt
std::string vniBigramPath()  { return cfgDir() + "/vni-bigram.txt"; } // VNI Esc theo cặp từ
std::string vniTypoPath()    { return cfgDir() + "/vni-typos.txt"; }  // VNI lỗi gõ riêng
// File riêng của app: ~/.config/vgo/apps/<tên chương trình>.txt
std::string appPath(const std::string &app) {
    std::string name;
    for (char c : app) name += (std::isalnum((unsigned char)c) || c == '.' || c == '-') ? c : '_';
    return cfgDir() + "/apps/" + name + ".txt";
}

// Log debug: CHỈ bật khi có file ~/.config/vgo/debug (kiểm lúc nạp addon). Ghi từng
// phím + app + chế độ + diff + surrounding text vào ~/.config/vgo/debug.log — có ghi
// cả chữ đã gõ, nên xoá file cờ + log khi xong việc.
// Không ghi ô mật khẩu/nhạy cảm/terminal (sudo hỏi pass trong terminal, app không báo
// được), và tự tắt sau 24h kể từ lúc tạo file cờ để không lỡ để log chạy mãi.
bool g_debug = false;
bool g_dbgKey = false;   // phím đang xử lý có được log không (dbgOn)
std::ofstream g_log;
void dbgInit() {
    std::error_code ec;
    auto t = std::filesystem::last_write_time(cfgDir() + "/debug", ec);
    g_debug = !ec && std::filesystem::file_time_type::clock::now() - t < std::chrono::hours(24);
    if (g_debug) g_log.open(cfgDir() + "/debug.log", std::ios::app);
    g_debug = g_debug && g_log;
}
bool dbgOn(InputContext *ic) {
    if (!g_debug) return false;
    static auto checked = std::chrono::steady_clock::now();
    if (std::chrono::steady_clock::now() - checked > std::chrono::minutes(1)) {
        checked = std::chrono::steady_clock::now();
        std::error_code ec;
        auto t = std::filesystem::last_write_time(cfgDir() + "/debug", ec);
        if (ec || std::filesystem::file_time_type::clock::now() - t >= std::chrono::hours(24)) {
            g_debug = false;
            g_log.close();
            return false;
        }
    }
    const auto &f = ic->capabilityFlags();
    if (f.testAny(CapabilityFlag::PasswordOrSensitive) || f.test(CapabilityFlag::Terminal))
        return false;
    // gnome-terminal không báo cờ Terminal (cap đo được: e001000032) -> nhận theo tên app.
    const std::string &prog = ic->program();
    for (const char *t : {"terminal", "konsole", "kitty", "alacritty", "wezterm", "foot",
                          "xterm", "tilix", "terminator", "ptyxis", "ghostty"})
        if (prog.find(t) != std::string::npos) return false;
    return true;
}
// Mô tả ngắn ô nhập: app, frontend, có surrounding không, text quanh con trỏ.
std::string dbgIC(InputContext *ic) {
    char flags[24];
    snprintf(flags, sizeof flags, "%llx",
             static_cast<unsigned long long>(static_cast<uint64_t>(ic->capabilityFlags())));
    std::string s = "prog='" + ic->program() + "' fe=" + std::string(ic->frontendName()) +
                    " flags=" + flags +
                    " sur=" + (ic->capabilityFlags().test(CapabilityFlag::SurroundingText) ? "1" : "0");
    const auto &sur = ic->surroundingText();
    if (sur.isValid()) {
        const std::string &t = sur.text();
        // chỉ lấy ~20 ký tự trước con trỏ cho gọn
        size_t cur = 0;
        std::vector<size_t> starts;
        for (unsigned i = 0; i < sur.cursor() && cur < t.size(); ++i) {
            starts.push_back(cur);
            cur += cpLen((unsigned char)t[cur]);
        }
        size_t from = starts.size() > 20 ? starts[starts.size() - 20] : 0;
        s += " cur=" + std::to_string(sur.cursor()) + " anc=" + std::to_string(sur.anchor()) +
             " before='" + t.substr(from, cur - from) + "'";
    } else {
        s += " sur=invalid";
    }
    return s;
}
template <typename... A>
void dbg(A &&...a) {
    if (!g_debug || !g_dbgKey) return;
    (g_log << ... << a);
    g_log << "\n";
    g_log.flush();
}

// App nền Chromium/Electron (Chrome, VS Code, Slack…) cài đặt surrounding-text
// xoá lỗi -> phải dùng preedit cho chúng.
bool isChromiumApp(const std::string &prog) {
    std::string p;
    for (char c : prog) p += (char)std::tolower((unsigned char)c);
    auto has = [&](const char *s) { return p.find(s) != std::string::npos; };
    return has("chrom") || has("electron") || has("slack") ||
           has("discord") || has("code");
}
// GNOME Wayland: Chromium/Electron chạy --enable-wayland-ime đi qua text-input của
// mutter, tới fcitx5 bằng frontend ibus và KHÔNG có tên app (program() rỗng), nên
// isChromiumApp() không bắt được. App GTK/terminal đi frontend dbus và có tên.
bool isChromiumIC(InputContext *ic) {
    const std::string &prog = ic->program();
    if (prog.empty() && std::string(ic->frontendName()) == "ibus") return true;
    return isChromiumApp(prog);
}
// Chromium/Electron trên GNOME Wayland thỉnh thoảng bỏ qua commitString — có khi cả
// lần thay (xoá + thêm): "co"->"cò" mà ô vẫn "co". Log: surrounding đúng với ô 105/108
// lần lệch, chỉ 1 lần chậm nhịp. Trước khi xoá theo diff, nếu chữ trước con trỏ không
// khớp state->shown thì lấy theo cái ô đang thật sự có: tiền tố của shown (đuôi bị rớt)
// hoặc prevShown / tiền tố của nó (rớt cả lần thay) — chọn chuỗi DÀI nhất còn khớp, để
// không xoá nhầm chữ của từ trước ("cáo"+i ra "aói") hay nhân chữ ("co"+fg ra "ccofg").
void resyncShown(InputContext *ic, VgoState *state) {
    const auto &sur = ic->surroundingText();
    if (!sur.isValid() || sur.cursor() != sur.anchor() || state->shown.empty()) return;
    const std::string &text = sur.text();
    size_t cur = 0;
    for (unsigned i = 0; i < sur.cursor() && cur < text.size(); ++i)
        cur += cpLen((unsigned char)text[cur]);
    auto endsWith = [&](const std::string &w) {
        return w.size() <= cur && text.compare(cur - w.size(), w.size(), w) == 0;
    };
    if (endsWith(state->shown)) return;
    // Mỗi từ chỉ resync 1 lần: vừa resync mà vẫn lệch thì nhiều khả năng surrounding đang
    // chậm nhịp (log "Group": resync lần 2 lùi về rỗng, gửi lại cả từ -> rối thêm).
    if (state->resynced) {
        dbg("  RESYNC skip (đã resync trong từ này)");
        return;
    }
    state->resynced = true;
    // Lần render trước là THAY chữ (xoá + thêm: "bi"->"bị") mà ô vẫn báo chữ cũ: log cho
    // thấy thường là lệnh xoá đã chạy, chữ mới bị bỏ, surrounding chưa kịp cập nhật
    // (6/8 lần) -> ô thật đang giữ phần chung ("b"). Tin surrounding ở đây ra "bjh".
    const std::string &prev = state->prevShown;
    if (!prev.empty() && state->shown.compare(0, prev.size(), prev) != 0 && endsWith(prev)) {
        size_t offB = 0;
        commonPrefixCp(state->shown, prev, offB);
        std::string common = prev.substr(0, offB);
        dbg("  RESYNC(thay) shown '", state->shown, "' -> '", common, "'");
        state->shown = common;
        return;
    }
    // Ứng viên: mọi tiền tố (theo code point) của shown và prevShown, dài trước.
    std::vector<std::string> cand;
    for (const std::string *w : {&state->shown, &state->prevShown}) {
        for (size_t i = w->size(); ; ) {
            cand.push_back(w->substr(0, i));
            if (i == 0) break;
            do { --i; } while (i > 0 && ((unsigned char)(*w)[i] & 0xC0) == 0x80);
        }
    }
    std::stable_sort(cand.begin(), cand.end(),
                     [](const std::string &a, const std::string &b) { return a.size() > b.size(); });
    for (const std::string &c : cand) {
        if (endsWith(c)) {
            dbg("  RESYNC shown '", state->shown, "' -> '", c, "'");
            state->shown = c;
            return;
        }
    }
}

bool g_dictLoaded = false;
void loadDictOnce() {
    if (g_dictLoaded) return;
    g_dictLoaded = true;
    vgo::dictLoadFile("/usr/share/vgo/en-base.txt", true);  // base Anh chuẩn (ship sẵn)
    vgo::dictLoadFile(userDictPath());                // Anh: lớp cá nhân (tự học)
    vgo::vnLoadFile("/usr/share/vgo/vn-base.txt");    // ép-Việt: base (ship sẵn)
    vgo::vnLoadFile(userVNDictPath());                // ép-Việt: lớp cá nhân (tự học)
    vgo::vnLexLoadFile("/usr/share/vgo/vn-syllables.txt");  // âm tiết + tần suất: tự sửa gõ nhầm
    vgo::bigramLoadFile("/usr/share/vgo/bigram-base.txt");  // ngữ cảnh từ trước: base
    vgo::bigramLoadFile(userBigramPath());                  // ngữ cảnh: lớp cá nhân
    vgo::typoLoadFile("telex", userTypoPath());                      // lỗi gõ riêng (tự học)
    vgo::vniLoadFile(vniRawPath(), true);                   // VNI Esc: giữ thô
    vgo::vniLoadFile(vniVNPath(), false);                   // VNI Esc: ra Việt
    vgo::ctxLoadFile("vni", vniBigramPath());               // VNI Esc theo cặp từ
    vgo::typoLoadFile("vni", vniTypoPath());                // VNI lỗi gõ riêng
}

// Nạp file riêng của app lần đầu gặp app đó.
void loadAppOnce(const std::string &app) {
    static std::set<std::string> loaded;
    if (app.empty() || !loaded.insert(app).second) return;
    vgo::appLoadFile(app, appPath(app));
}
// Esc trong app: nhớ riêng cho app (thắng lựa chọn chung khi các app chọn khác nhau).
void learnApp(const std::string &app, const char *kind, const std::string &w, bool keepRaw) {
    if (app.empty() || w.size() < 2) return;
    vgo::appSet(app, kind, w, keepRaw ? 1 : -1);
    try {
        std::filesystem::create_directories(std::filesystem::path(appPath(app)).parent_path());
    } catch (...) {}
    vgo::appSaveFile(app, appPath(app));
}

void appendLine(const std::string &path, const std::string &w) {
    try {
        std::filesystem::create_directories(std::filesystem::path(path).parent_path());
    } catch (...) {}
    std::ofstream f(path, std::ios::app);
    if (f) f << w << "\n";
}
// Xoá mọi dòng đúng bằng w khỏi file cá nhân.
void removeLine(const std::string &path, const std::string &w) {
    std::ifstream in(path);
    if (!in) return;
    std::string out, line;
    bool found = false;
    while (std::getline(in, line)) {
        if (line == w) { found = true; continue; }
        out += line + "\n";
    }
    in.close();
    if (!found) return;
    std::ofstream f(path, std::ios::trunc);
    if (f) f << out;
}
// Esc "dạy" từ: thêm vào danh sách tương ứng + ghi file cá nhân (nếu chưa có),
// và GỠ khỏi danh sách bên kia — lần lật gần nhất thắng (trước đây từ kẹt ở cả 2
// file thì ép-Việt luôn thắng, lật về Anh không bao giờ ăn: "this is" -> "thí í").
void learnEnglish(std::string w) {
    for (char &c : w) c = (char)std::tolower((unsigned char)c);
    if (w.size() < 2) return;
    if (vgo::vnContains(w)) { vgo::vnRemoveWord(w); removeLine(userVNDictPath(), w); }
    if (vgo::dictContains(w)) return;
    vgo::dictAddWord(w);
    appendLine(userDictPath(), w);
}
void learnVN(std::string w) {
    for (char &c : w) c = (char)std::tolower((unsigned char)c);
    if (w.size() < 2) return;
    // Gỡ khỏi lớp Anh cá nhân (bộ nhớ + file) ngay, không đợi restart. Base giữ
    // nguyên: luật "từ trước ra Anh" vẫn cần biết "is" là từ Anh.
    vgo::dictRemoveWord(w);
    removeLine(userDictPath(), w);
    if (vgo::vnContains(w)) return;
    vgo::vnAddWord(w);
    appendLine(userVNDictPath(), w);
}

// Esc có từ trước -> chỉ nhớ ĐÚNG CẶP này (bigram), không nhớ cả từ:
// lật "xe bus" sang Anh không làm "cho con bus" hết ra "bú".
void learnBigram(std::string prev, std::string w, bool english) {
    for (char &c : prev) c = (char)std::tolower((unsigned char)c);
    for (char &c : w) c = (char)std::tolower((unsigned char)c);
    if (w.size() < 2 || vgo::bigramLookup(prev, w) == (english ? 1 : -1)) return;
    vgo::bigramAdd(prev, w, english);
    appendLine(userBigramPath(), prev + " " + w + (english ? " en" : " vn"));
}

// VNI Esc: nhớ chung (2 file, lần lật gần nhất thắng). Chỉ từ có số mới đáng nhớ —
// VNI không có số thì chữ ra y như phím gõ.
void learnVni(std::string w, bool keepRaw) {
    for (char &c : w) c = (char)std::tolower((unsigned char)c);
    if (w.size() < 2 || w.find_first_of("0123456789") == std::string::npos) return;
    if (vgo::vniLookup(w) == (keepRaw ? 1 : -1)) return;
    vgo::vniLearn(w, keepRaw);
    removeLine(keepRaw ? vniVNPath() : vniRawPath(), w);
    appendLine(keepRaw ? vniRawPath() : vniVNPath(), w);
}

// VNI Esc có từ trước -> chỉ nhớ ĐÚNG CẶP này (như bigram Telex): lật "giấy a4" về thô
// không làm "a4" ở chỗ khác cũng ra thô.
void learnVniCtx(std::string prev, std::string w, bool keepRaw) {
    for (char &c : prev) c = (char)std::tolower((unsigned char)c);
    for (char &c : w) c = (char)std::tolower((unsigned char)c);
    if (w.size() < 2 || w.find_first_of("0123456789") == std::string::npos) return;
    if (vgo::ctxGet("vni", prev, w) == (keepRaw ? 1 : -1)) return;
    vgo::ctxSet("vni", prev, w, keepRaw ? 1 : -1);
    appendLine(vniBigramPath(), prev + " " + w + (keepRaw ? " raw" : " vn"));
}

// Xoá từ không ra tiếng Việt rồi gõ lại thành âm tiết đúng -> ghi 1 lần gặp lỗi gõ.
// kind = "telex" / "vni" (mỗi kiểu gõ 1 file riêng).
void noteTypo(const std::string &kind, const std::string &bad, const std::string &good) {
    if (!vgo::typoLearnable(bad, good)) return;
    std::string b = bad, g = good;
    for (char &c : b) c = (char)std::tolower((unsigned char)c);
    for (char &c : g) c = (char)std::tolower((unsigned char)c);
    vgo::typoNote(kind, b, g);
    appendLine(kind == "vni" ? vniTypoPath() : userTypoPath(), b + " " + g);
}

} // namespace

VgoEngine::VgoEngine(Instance *instance)
    : instance_(instance),
      factory_([](InputContext &) { return new VgoState; }) {
    instance_->inputContextManager().registerProperty("vgoState", &factory_);
    loadDictOnce();
    reloadConfig();
    dbgInit();
}

constexpr char kConfigFile[] = "conf/vgo.conf";

void VgoEngine::reloadConfig() { readAsIni(config_, kConfigFile); }

void VgoEngine::setConfig(const RawConfig &raw) {
    config_.load(raw, true);
    safeSaveAsIni(config_, kConfigFile);
}

// Nhãn trên khay: T = Telex, V = VNI.
std::string VgoEngine::subModeLabelImpl(const InputMethodEntry &, InputContext &) {
    return vniMode() ? "V" : "T";
}

// Áp engine.display() ra ô nhập: không-preedit (ghi-đè surrounding theo diff),
// hoặc fallback preedit nếu app không hỗ trợ surrounding text.
void VgoEngine::render(InputContext *ic, VgoState *state) {
    std::string next = state->display();
    // Chromium/Electron: surrounding-text xoá lỗi -> dùng preedit (else-branch),
    // trừ khi người dùng bật thử "không gạch chân" (chạy được trên KDE Wayland).
    bool canCommit = ic->capabilityFlags().test(CapabilityFlag::SurroundingText) &&
                     (!isChromiumApp(ic->program()) || *config_.chromiumNoPreedit);
    if (canCommit) {
        if (state->shown.empty()) state->resynced = false;   // từ mới
        if (isChromiumIC(ic)) resyncShown(ic, state);
        size_t offB = 0;
        int common = commonPrefixCp(state->shown, next, offB);
        int toDelete = cpCount(state->shown) - common;
        dbg("  render commit: shown='", state->shown, "' next='", next, "' del=", toDelete,
            " add='", next.substr(offB), "'");
        if (toDelete > 0) {
            // An toàn: KHÔNG xoá quá số ký tự thực có trước con trỏ. Nếu state->shown
            // lệch pha với ô nhập thật (app tự xoá field, cursor nhảy, focus đổi, phím
            // rớt qua RDP…), toDelete có thể lớn hơn text thật -> mutter
            // meta_wayland_text_input_focus_delete_surrounding assert (before >= start)
            // -> abort -> sập cả GNOME shell. Clamp theo surroundingText: xấu nhất chỉ
            // sót vài ký tự (cosmetic), KHÔNG bao giờ sập session.
            const auto &sur = ic->surroundingText();
            if (sur.isValid() && toDelete > static_cast<int>(sur.cursor())) {
                dbg("  CLAMP del ", toDelete, " -> ", sur.cursor());
                toDelete = static_cast<int>(sur.cursor());
            }
            if (toDelete > 0) ic->deleteSurroundingText(-toDelete, toDelete);
        }
        if (offB < next.size()) ic->commitString(next.substr(offB));
        state->prevShown = state->shown;
        state->shown = next;
        state->usingPreedit = false;
    } else {
        dbg("  render preedit: '", next, "'");
        state->usingPreedit = true;
        state->shown.clear();
        showPreedit(ic, state);
    }
}

void VgoEngine::showPreedit(InputContext *ic, VgoState *state) {
    std::string s = state->display();
    Text preedit;
    preedit.append(s, TextFormatFlag::Underline);
    preedit.setCursor(static_cast<int>(s.size()));
    if (ic->capabilityFlags().test(CapabilityFlag::Preedit)) {
        ic->inputPanel().setClientPreedit(preedit);
    } else {
        ic->inputPanel().setPreedit(preedit);
    }
    ic->updatePreedit();
    ic->updateUserInterface(UserInterfaceComponent::InputPanel);
}

// boundary = ký tự ranh giới vừa gõ (space, dấu câu) để giữ ngữ cảnh cho bigram;
// 0 = phím khác (Enter, mũi tên, Ctrl+…) -> con trỏ có thể đã nhảy, bỏ ngữ cảnh.
void VgoEngine::finalize(InputContext *ic, VgoState *state, uint32_t boundary) {
    // Chốt bản tự sửa bằng space/dấu câu -> cho phép Backspace hoàn tác (chỉ chế độ
    // surrounding; preedit = Chromium, xoá text đã commit không tin được).
    state->canRevert = !state->vni && boundary && !state->usingPreedit &&
                       !state->engine.empty() && state->engine.isCorrected();
    dbg("  finalize: vni=", state->vni, " raw='", state->vni ? state->vniEngine.raw() : state->engine.raw(),
        "' disp='", state->display(), "' boundary=", boundary, " canRevert=", state->canRevert);
    if (state->canRevert) {
        state->revRaw = state->engine.raw();
        state->revShown = state->engine.display();
        state->revSep = utf8::UCS4ToUTF8(boundary);
    }
    if (state->usingPreedit && !state->empty()) {
        ic->commitString(state->display());
        ic->inputPanel().reset();
        ic->updatePreedit();
        ic->updateUserInterface(UserInterfaceComponent::InputPanel);
    }
    // Vừa xoá một từ không ra tiếng Việt rồi gõ lại thành âm tiết đúng -> ghi lỗi gõ riêng.
    if (!state->vni && !state->badRaw.empty() && !state->engine.empty() &&
        !state->engine.isShowingRaw() && state->engine.complete())
        noteTypo("telex", state->badRaw, state->engine.raw());
    if (state->vni && !state->badRaw.empty() && !state->vniEngine.empty() &&
        state->vniEngine.showingVN() && !state->vniEngine.isCorrected() &&
        state->vniEngine.complete())
        noteTypo("vni", state->badRaw, state->vniEngine.raw());
    state->badRaw.clear();
    if (state->vni) {
        state->vniEngine.endWord(boundary);
        if (!boundary) state->vniEngine.clearContext();
    } else {
        state->engine.endWord(boundary);
        if (!boundary) state->engine.clearContext();
    }
    state->shown.clear();
    state->usingPreedit = false;
}

// Backspace ngay sau khi chốt bản tự sửa: thay "còn " bằng "ccofn " (LatinIME
// revertCommit). Chỉ làm khi text thật trước con trỏ khớp ĐÚNG cái đã chốt — lệch pha
// (app tự sửa text, con trỏ nhảy, phím rớt qua RDP) thì trả false để Backspace thường,
// không bao giờ xoá mù (xem clamp trong render()). Không học gì: lỡ tay 1 lần không được
// tắt vĩnh viễn tự sửa cho từ đó; muốn dạy thì Esc.
bool VgoEngine::revertCorrection(InputContext *ic, VgoState *state) {
    if (!state->canRevert) return false;
    state->canRevert = false;
    const std::string committed = state->revShown + state->revSep;
    const auto &sur = ic->surroundingText();
    if (!sur.isValid() || sur.anchor() != sur.cursor()) return false;
    const std::string &text = sur.text();
    size_t cur = 0;
    for (unsigned i = 0; i < sur.cursor() && cur < text.size(); ++i)
        cur += cpLen((unsigned char)text[cur]);
    if (cur < committed.size() ||
        text.compare(cur - committed.size(), committed.size(), committed) != 0) {
        dbg("  revert SKIP: '", committed, "' không khớp text trước con trỏ");
        return false;
    }
    int len = cpCount(committed);
    dbg("  REVERT: '", committed, "' -> '", state->revRaw + state->revSep, "'");
    ic->deleteSurroundingText(-len, len);
    ic->commitString(state->revRaw + state->revSep);
    state->engine.clearContext();
    return true;
}

void VgoEngine::keyEvent(const InputMethodEntry &, KeyEvent &keyEvent) {
    if (keyEvent.isRelease()) {
        return;
    }
    auto *ic = keyEvent.inputContext();
    auto *state = ic->propertyFor(&factory_);
    Key key = keyEvent.key();
    // Ô mật khẩu / nhạy cảm (OTP…): không bỏ dấu, không học, không log — phím đi thẳng.
    if (ic->capabilityFlags().testAny(CapabilityFlag::PasswordOrSensitive)) {
        state->engine.reset();
        state->engine.clearContext();
        state->vniEngine.reset();
        state->vniEngine.clearContext();
        state->badRaw.clear();
        state->shown.clear();
        state->canRevert = false;
        g_dbgKey = false;
        return;
    }
    g_dbgKey = dbgOn(ic);
    if (g_dbgKey) {   // dt = ms từ phím trước (đo gõ nhanh có làm Chrome báo surrounding chậm)
        static auto last = std::chrono::steady_clock::now();
        auto now = std::chrono::steady_clock::now();
        long dt = std::chrono::duration_cast<std::chrono::milliseconds>(now - last).count();
        last = now;
        dbg("key ", key.toString(), " dt=", dt, " | ", dbgIC(ic));
    }
    // Hoàn tác tự sửa chỉ dành cho Backspace NGAY sau khi chốt
    if (!key.check(FcitxKey_BackSpace)) state->canRevert = false;

    // App đang gõ: lựa chọn Esc riêng của app thắng lựa chọn chung.
    const std::string &app = ic->program();
    loadAppOnce(app);
    state->engine.setApp(app);
    state->vniEngine.setApp(app);

    // Vừa đổi kiểu gõ trong cài đặt -> chốt từ đang gõ dở bằng kiểu cũ.
    if (state->vni != vniMode()) {
        finalize(ic, state);
        state->engine.clearContext();
        state->vniEngine.clearContext();
        state->vni = vniMode();
    }

    // Nút LẬT 2 CHIỀU (Esc khi đang gõ dở): Anh <-> Việt + tự nhớ.
    // Dùng phím không-modifier vì app nuốt tổ hợp Ctrl trước khi tới vgo.
    if (key.check(FcitxKey_Escape)) {
        if (state->vni) {           // VNI: lật từ này + tự nhớ (như Telex)
            state->badRaw.clear();  // Esc = người gõ tự quyết, không học lỗi gõ từ từ này
            if (!state->vniEngine.empty()) {
                bool wasVN = state->vniEngine.showingVN();
                std::string word = state->vniEngine.raw();
                const std::string &prev = state->vniEngine.prev();  // rỗng = đầu dòng
                if (prev.empty()) {                 // nhớ cả từ: chung + riêng app
                    learnVni(word, wasVN);
                    if (word.find_first_of("0123456789") != std::string::npos)
                        learnApp(app, "vni", word, wasVN);
                } else {
                    learnVniCtx(prev, word, wasVN); // chỉ nhớ đúng cặp từ này
                }
                // Từ đã học có thể đã tự lật; chưa thì lật tay cho từ đang gõ.
                if (state->vniEngine.showingVN() == wasVN) state->vniEngine.flip();
                render(ic, state);
                keyEvent.filterAndAccept();
            }
            return;
        }
        state->badRaw.clear();      // Esc = người gõ tự quyết, không học lỗi gõ từ từ này
        if (!state->engine.empty()) {
            std::string word = state->engine.raw();
            const std::string &prev = state->engine.prev();  // rỗng = đầu dòng / mất ngữ cảnh
            if (state->engine.isShowingRaw()) {   // đang ra Anh -> lật sang Việt
                // Chỉ LƯU khi bản Việt là âm tiết (hoặc tiền tố) hợp lệ / viết tắt không
                // nguyên âm ("đc"). Gõ nhầm ("ccofn") thì lật lần này thôi: lưu typo chỉ
                // làm bẩn danh sách — tự sửa gõ nhầm đã lo phần đó.
                bool keep = state->engine.plausible() ||
                            word.find_first_of("aeiouyAEIOUY") == std::string::npos;
                state->engine.forceVN();
                if (keep) {
                    if (prev.empty()) { learnVN(word); learnApp(app, "telex", word, false); }
                    else learnBigram(prev, word, false);
                }
            } else {                              // đang ra Việt -> lật sang Anh
                state->engine.forceRaw();
                if (prev.empty()) { learnEnglish(word); learnApp(app, "telex", word, true); }
                else learnBigram(prev, word, true);
            }
            render(ic, state);
            keyEvent.filterAndAccept();
            return;
        }
        return;  // không gõ dở -> để app xử Esc bình thường
    }

    // Phím tắt khác (Ctrl/Alt/Super) -> chốt từ rồi cho phím đi tiếp.
    if (key.states().testAny(
            KeyStates{KeyState::Ctrl, KeyState::Alt, KeyState::Super})) {
        finalize(ic, state);
        return;
    }

    // Backspace
    if (key.check(FcitxKey_BackSpace)) {
        if (state->vni) {
            if (state->vniEngine.empty()) {
                state->badRaw.clear();             // xoá lấn sang chữ đã chốt
                state->vniEngine.clearContext();   // ngữ cảnh không còn đúng
                return;
            }
            // Bắt đầu xoá một từ hỏng (số không thành dấu được) -> nhớ phím thô để nếu
            // gõ lại thành âm tiết đúng thì học lỗi gõ (xem finalize()).
            if (state->badRaw.empty() && state->vniEngine.rejected())
                state->badRaw = state->vniEngine.raw();
            state->vniEngine.backspace();
            if (state->usingPreedit) showPreedit(ic, state);
            else render(ic, state);
            keyEvent.filterAndAccept();
            return;
        }
        if (state->engine.empty()) {
            state->badRaw.clear();         // xoá lấn sang chữ đã chốt: đang sửa chỗ khác
            if (revertCorrection(ic, state)) {
                keyEvent.filterAndAccept();
                return;
            }
            state->engine.clearContext();  // app xoá chữ đã chốt -> ngữ cảnh không còn đúng
            return;
        }
        // Bắt đầu xoá một từ không ra tiếng Việt (không phải bản tự sửa) -> nhớ phím thô
        // để nếu gõ lại thành âm tiết đúng thì học lỗi gõ (xem finalize()).
        if (state->badRaw.empty() && state->engine.raw().size() >= 2 &&
            state->engine.isShowingRaw() && !state->engine.plausible())
            state->badRaw = state->engine.raw();
        if (state->usingPreedit) {
            state->engine.backspace();
            showPreedit(ic, state);
            keyEvent.filterAndAccept();
        } else {
            // No-preedit: lùi 1 phím rồi GHI-ĐÈ lại app text (cùng cơ chế gõ thường),
            // KHÔNG reset — để "bị"+lỡ'x'="bĩ" backspace về "bị" thay vì để app tụt xuống "b".
            state->engine.backspace();
            render(ic, state);   // diff-overwrite: sửa đuôi; rỗng thì render xoá nốt
            keyEvent.filterAndAccept();
        }
        return;
    }

    // Chữ cái a-z / A-Z -> nạp engine. VNI: số (hàng phím trên, không phải bàn phím
    // số) chỉ nạp khi đang gõ dở một từ — số đứng đầu ("2026") là số thường.
    uint32_t code = Key::keySymToUnicode(key.sym());
    bool isLetter = (code >= 'a' && code <= 'z') || (code >= 'A' && code <= 'Z');
    if (state->vni) {
        bool isKeypad = key.sym() >= FcitxKey_KP_Space && key.sym() <= FcitxKey_KP_9;
        bool isDigit = code >= '0' && code <= '9' && !isKeypad && !state->vniEngine.empty();
        if (isLetter || isDigit) {
            state->vniEngine.key(static_cast<char>(code));
            render(ic, state);
            keyEvent.filterAndAccept();
            return;
        }
    } else if (isLetter) {
        state->engine.key(static_cast<char>(code));
        render(ic, state);
        keyEvent.filterAndAccept();
        return;
    }

    // Ranh giới từ (space, dấu câu, Enter, mũi tên…) -> chốt rồi cho đi tiếp.
    bool printable = code >= 0x20 && code != 0x7f;
    finalize(ic, state, printable ? code : 0);
}

void VgoEngine::reset(const InputMethodEntry &, InputContextEvent &event) {
    auto *ic = event.inputContext();
    auto *state = ic->propertyFor(&factory_);
    state->engine.reset();
    state->engine.clearContext();
    state->vniEngine.reset();
    state->vniEngine.clearContext();
    state->badRaw.clear();
    state->shown.clear();
    state->usingPreedit = false;
    ic->inputPanel().reset();
    ic->updatePreedit();
    ic->updateUserInterface(UserInterfaceComponent::InputPanel);
}

FCITX_ADDON_FACTORY(VgoEngineFactory)
