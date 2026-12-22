/// Process boundary for the optional notes finder.
///
/// The recorder never depends on a concrete process launcher. Tests can use a
/// fake that records the requested batch folder without starting Python.
abstract interface class FinderPort {
  bool get available;

  Future<void> startBatch(String batchFolder,
      {bool reference = false, bool clips = true});
}

abstract interface class CoachPort {
  bool get coachAvailable;

  Future<void> refreshCoach();

  Future<void> recordVerdict(int cardId, String verdict);

  Future<void> openSource(String url);
}
