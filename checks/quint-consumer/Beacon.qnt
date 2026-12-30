module Beacon {
  var level: int
  action init = level' = 0
  action step = level' = if (level == 2) 0 else level + 1
  val inRange = level >= 0 and level <= 2
  val belowTwo = level < 2
}
