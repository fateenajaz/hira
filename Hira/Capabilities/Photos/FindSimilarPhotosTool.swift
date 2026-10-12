import Foundation
import FoundationModels

struct FindSimilarPhotosTool: Tool {
    let name = "findSimilarPhotos"
    let description = "Find review-only visually similar still photos using local Vision feature prints. Never labels them exact and never proposes automatic deletion."
    let photos: PhotosRuntime

    @Generable
    struct Arguments {
        @Guide(description: "Optional recent-day window, such as 7 for last week; nil uses Hira's bounded most-recent-image batch.")
        var recentDays: Int?
    }

    func call(arguments: Arguments) async throws -> String {
        let days = arguments.recentDays.map { min(max($0, 1), 3_650) }
        let since = days.flatMap { Calendar.current.date(byAdding: .day, value: -$0, to: Date()) }
        return await photos.findSimilarPhotos(since: since).modelOutput()
    }
}
