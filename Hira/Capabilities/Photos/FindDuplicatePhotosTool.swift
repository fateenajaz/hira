import FoundationModels

struct FindDuplicatePhotosTool: Tool {
    let name = "findDuplicatePhotos"
    let description = "Scan local still-photo originals for deterministic exact SHA-256 duplicate groups. Returns only a compact summary; details stay in Hira's review UI."
    let photos: PhotosRuntime

    @Generable struct Arguments {}

    func call(arguments: Arguments) async throws -> String {
        await photos.findExactDuplicates().modelOutput()
    }
}
