import PaperEngine

/// Which of the phone's cameras the player's one capture session runs, and which session is
/// the current one. Imported Origami Camera patches pick the camera (`DeviceEffect.cameraFacing`);
/// with no request the player's own camera, the back one, runs. Each session the player starts
/// is numbered, so a start still waiting on permission, and a photo an earlier session took,
/// are told apart from the current session's and dropped. Kept apart from AVFoundation so it
/// is tested without a camera.
struct CameraSelection {
    /// The camera asked for; nil: the player's own.
    private(set) var requested: CameraFacing?
    /// The session started last, or let go of; 0 before any.
    private(set) var session = 0
    /// Only the current session's photos, by their settings' unique IDs.
    private var photos: [Int64: CameraPhoto] = [:]

    /// The camera a session starts with now.
    var facing: CameraFacing { requested ?? .rear }

    /// Takes a new request; true when it names the other camera than the one a session
    /// runs, so the running session has to give way to one of the camera asked for.
    mutating func request(_ facing: CameraFacing?) -> Bool {
        let before = self.facing
        requested = facing
        return self.facing != before
    }

    /// A session starts, or the current one goes: every earlier one, its photos with it, is
    /// stale. Returns the new session's number.
    mutating func advance() -> Int {
        session += 1
        photos = [:]
        return session
    }

    func isCurrent(_ session: Int) -> Bool { session == self.session }

    /// The current session is asked for the photo `id`.
    mutating func capturing(_ id: Int64, for destination: CameraPhoto) -> Bool {
        if case let .image(_, camera) = destination, camera != facing { return false }
        photos[id] = destination
        return true
    }

    /// A stopped session or a duplicate callback no longer has a destination.
    mutating func took(_ id: Int64) -> CameraPhoto? { photos.removeValue(forKey: id) }
}
