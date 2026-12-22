import Foundation

/// The settings that cost the most battery, remembered so battery saver can undo itself.
public struct PowerSettings: Codable, Equatable {
    public let noise: UInt8?
    public let gameMode: Bool?
    public let volumeBoost: Bool?

    public init(_ state: BudsState) {
        noise = state.noise?.rawValue
        gameMode = state.gameMode
        volumeBoost = state.volumeBoost
    }

    /// Turns off only what is on, so nothing is sent that would change nothing.
    public var saveCommands: [Command] {
        var commands: [Command] = []
        if let noise = noise, noise != NoiseMode.off.rawValue { commands.append(.setNoise(.off)) }
        if gameMode == true { commands.append(.setGame(false)) }
        if volumeBoost == true { commands.append(.setBoost(false)) }
        return commands
    }

    public var restoreCommands: [Command] {
        var commands: [Command] = []
        if let noise = noise.flatMap(NoiseMode.init(rawValue:)), noise != .off { commands.append(.setNoise(noise)) }
        if gameMode == true { commands.append(.setGame(true)) }
        if volumeBoost == true { commands.append(.setBoost(true)) }
        return commands
    }
}
