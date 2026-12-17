import AppKit
import PlumeCore
import PlumeUI

enum UpdateOfferChoice {
    case update
    case later
    case skip
}

/// Modal alerts shown by `Updater`, kept separate from the check/download/install
/// state machine.
enum UpdateAlerts {
    static func presentOffer(_ candidate: UpdateCandidate,
                             current: AppVersion,
                             manual: Bool) -> UpdateOfferChoice {
        let installed = L.t("Bạn đang dùng Plume \(current).", "You have Plume \(current).")
        var buttons = [L.t("Cập nhật", "Update"), L.t("Để sau", "Later")]
        if !manual { buttons.append(L.t("Bỏ qua phiên bản này", "Skip This Version")) }
        switch AlertPresenter.presentModal(
            title: L.t("Có bản \(candidate.title)", "\(candidate.title) is available"),
            detail: candidate.notes.isEmpty ? installed : candidate.notes + "\n\n" + installed,
            buttons: buttons,
            userInitiated: manual
        ) {
        case .alertFirstButtonReturn:
            return .update
        case .alertThirdButtonReturn where !manual:
            return .skip
        default:
            return .later
        }
    }

    /// `page` is the release's DMG, for installing by hand. A Mac too old for
    /// this release gets no link: the DMG would not run there either.
    static func presentFailure(_ failure: UpdateFailure, page: URL? = nil) {
        var target = page
        if case .needsNewerSystem = failure { target = nil }
        let buttons = target == nil ? [] : ["OK", L.t("Mở trang tải về", "Open Download Page")]
        if AlertPresenter.presentModal(title: failure.title, detail: failure.detail,
                                       buttons: buttons, style: .warning)
            == .alertSecondButtonReturn, let target {
            NSWorkspace.shared.open(target)
        }
    }

    /// Only the latest release is read, so a version between it and this one
    /// that still runs here is unknown (a Mac that missed the last release
    /// for its macOS): never claim this is the newest for this Mac.
    static func presentLatestNeedsNewerSystem(_ current: AppVersion, newer: AppVersion,
                                              needs minimum: String) {
        AlertPresenter.presentModal(
            title: L.t("Plume \(newer) cần macOS \(minimum) trở lên",
                       "Plume \(newer) needs macOS \(minimum) or later"),
            detail: L.t("Máy này đang dùng Plume \(current).", "This Mac has Plume \(current).")
        )
    }

    static func presentUpToDate(_ current: AppVersion) {
        AlertPresenter.presentModal(
            title: L.t("Bạn đang dùng bản mới nhất", "You're up to date"),
            detail: L.t("Plume \(current) là phiên bản mới nhất.", "Plume \(current) is the newest version.")
        )
    }

    static func presentIneligible(_ reason: UpdateEligibility) {
        let detail: String
        switch reason {
        case .ok: return
        case .devBuild, .notDeveloperID:
            detail = L.t("Đây là bản build cục bộ. Chỉ bản phát hành chính thức mới tự cập nhật.",
                         "This is a local build. Only official releases update themselves.")
        case .noPublicKey:
            detail = L.t("Bản này chưa được cấu hình khoá cập nhật.",
                         "This build has no update key configured.")
        case .translocated, .readOnlyVolume:
            detail = L.t("Plume đang chạy từ ảnh đĩa hoặc thư mục tải về. Hãy kéo Plume vào thư mục Applications rồi mở lại.",
                         "Plume is running from a disk image or the Downloads folder. Move it to Applications and open it again.")
        case .notWritable:
            detail = L.t("Tài khoản này không có quyền ghi vào thư mục chứa Plume.",
                         "This account cannot write to the folder Plume is in.")
        }
        presentFailure(.ineligible(detail))
    }

    static func presentInstalledNeedsManualRelaunch(_ version: AppVersion) {
        AlertPresenter.presentModal(
            title: L.t("Đã cài Plume \(version)", "Plume \(version) is installed"),
            detail: L.t("Thoát và mở lại Plume để dùng bản mới.", "Quit and reopen Plume to use it.")
        )
    }
}
