enum SendDisposition: Sendable {
  case completed
  case requeueAfterPark
  case halt
}
