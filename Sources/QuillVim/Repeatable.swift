enum InsertKind: Equatable, Sendable {
    case i
    case a
    case I
    case A
    case o
    case O
    case s
    case change
}

enum OperatorKind: Equatable, Sendable {
    case delete
    case change
    case yank
    case indent
    case unindent
    case lowercase
    case uppercase
    case toggleCase

    init?(character: Character) {
        switch character {
        case "d": self = .delete
        case "c": self = .change
        case "y": self = .yank
        case ">": self = .indent
        case "<": self = .unindent
        default: return nil
        }
    }

    /// `gu`, `gU`, `g~`.
    init?(afterG character: Character) {
        switch character {
        case "u": self = .lowercase
        case "U": self = .uppercase
        case "~": self = .toggleCase
        default: return nil
        }
    }

    /// The key that repeats a `g` operator for whole lines: `guu`, `gUU`, `g~~`.
    var doubledKey: Character? {
        switch self {
        case .lowercase: return "u"
        case .uppercase: return "U"
        case .toggleCase: return "~"
        default: return nil
        }
    }
}

struct FindSpec: Equatable {
    var kind: FindKind
    var target: Character
}

enum RepeatTarget: Equatable {
    case motion(MotionKind, count: Int, find: FindSpec?)
    case textObject(TextObjectKind)
    case line(Int)
    case characterCount(Int)
    case visualLines(Int)
}

enum Repeatable: Equatable {
    case insert(kind: InsertKind, text: String, count: Int)
    case operate(OperatorKind, count: Int, target: RepeatTarget, inserted: String?)
    case replace(count: Int, Character)
    case toggleCase(count: Int)
    case join(count: Int, spaced: Bool)
    case put(after: Bool, count: Int)
    /// Re-dispatch a host command. Used for resolve-comment so `.` repeats it.
    case command(String)

    var count: Int {
        switch self {
        case .insert(_, _, let n), .operate(_, let n, _, _), .replace(let n, _), .toggleCase(let n), .join(let n, _), .put(_, let n):
            return n
        case .command:
            return 1
        }
    }

    func withCount(_ n: Int) -> Repeatable {
        switch self {
        case .insert(let kind, let text, _):
            return .insert(kind: kind, text: text, count: n)
        case .operate(let op, _, let target, let inserted):
            let counted: RepeatTarget
            switch target {
            case .motion(let kind, _, let find): counted = .motion(kind, count: n, find: find)
            case .textObject: counted = target
            case .line: counted = .line(n)
            case .characterCount: counted = .characterCount(n)
            case .visualLines: counted = .visualLines(n)
            }
            return .operate(op, count: n, target: counted, inserted: inserted)
        case .replace(_, let ch): return .replace(count: n, ch)
        case .toggleCase: return .toggleCase(count: n)
        case .join(_, let spaced): return .join(count: n, spaced: spaced)
        case .put(let after, _): return .put(after: after, count: n)
        case .command: return self
        }
    }
}
