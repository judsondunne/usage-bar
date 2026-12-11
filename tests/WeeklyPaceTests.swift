import Foundation

@main
struct WeeklyPaceTests {
    static func main() {
        let now = Date(timeIntervalSince1970: 1800000000)
        func pace(_ used: Double, _ remaining: TimeInterval, _ goal: Double = 100) -> WeeklyPace? {
            WeeklyPace(used: used, resetsAt: now.addingTimeInterval(remaining), now: now, goal: goal)
        }
        assert(pace(0, WeeklyPace.week)?.expected == 0)
        assert(pace(50, WeeklyPace.week / 2)?.expected == 50)
        assert(pace(50, WeeklyPace.week / 2)?.status == "On pace")
        assert(pace(20, WeeklyPace.week / 2)?.status == "30 pts behind")
        assert(pace(70, WeeklyPace.week / 2)?.status == "20 pts ahead")
        assert(pace(25, WeeklyPace.week / 2, 50)?.expected == 25)
        assert(pace(120, 60)?.used == 100)
        assert(pace(10, 0) == nil)
        assert(pace(10, -60) == nil)
        assert(pace(10, WeeklyPace.week + 60) == nil)
        assert(pace(.nan, 60) == nil)
        assert(WeeklyPace(used: 10, resetsAt: nil, now: now) == nil)
        let later = WeeklyPace(used: 50, resetsAt: now.addingTimeInterval(WeeklyPace.week / 2), now: now.addingTimeInterval(WeeklyPace.week / 4))!
        assert(later.expected == 75)
        print("PASS: weekly start, midpoint, goal changes, ahead/behind, stale reset, missing data, and time advancement")
    }
}
