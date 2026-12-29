import SwiftUI

/// Artwork exported from the Room to Create promo's 3D renderer.
enum PromoArtwork: String {
    case folderImages = "PromoFolderImages"
    case folderVideos = "PromoFolderVideos"
    case folderAudio = "PromoFolderAudio"
    case folderDocuments = "PromoFolderDocuments"
    case folderInstallers = "PromoFolderInstallers"
    case folderArchives = "PromoFolderArchives"
    case protectedFolder = "PromoProtectedFolder"
    case smartScan = "PromoSectionSmartScan"
    case cleanUp = "PromoSectionCleanUp"
    case largeFiles = "PromoSectionLargeFiles"
    case duplicates = "PromoSectionDuplicates"
    case organize = "PromoSectionOrganize"
    case photos = "PromoSectionPhotos"
    case diskUsage = "PromoSectionDiskUsage"
    case apps = "PromoSectionApps"
    case loginItems = "PromoSectionLoginItems"
    case maintenance = "PromoSectionMaintenance"
    case systemMonitor = "PromoSectionSystemMonitor"
    case settings = "PromoSectionSettings"
}

/// The transparent artwork can sit on either appearance's native surfaces.
struct PromoIcon: View {
    let artwork: PromoArtwork
    let size: CGFloat

    init(_ artwork: PromoArtwork, size: CGFloat) {
        self.artwork = artwork
        self.size = size
    }

    var body: some View {
        Image(artwork.rawValue)
            .renderingMode(.original)
            .resizable()
            .interpolation(.high)
            .scaledToFit()
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}

extension AppSection {
    var artwork: PromoArtwork {
        switch self {
        case .smartScan: .smartScan
        case .cleanUp: .cleanUp
        case .largeFiles: .largeFiles
        case .duplicates: .duplicates
        case .organize: .organize
        case .photos: .photos
        case .diskUsage: .diskUsage
        case .apps: .apps
        case .loginItems: .loginItems
        case .maintenance: .maintenance
        case .systemMonitor: .systemMonitor
        case .settings: .settings
        }
    }
}
