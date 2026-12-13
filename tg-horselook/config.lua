Config = {}

Config.UseMarker = true
Config.UseStateBag = false
Config.StateBagKey = ''

Config.MenuHorses = 'gum'

Config.MaxRenderWaitMs = 2000
Config.WatchMs = 1000
Config.WatchRange = 150.0
Config.SentinelRange = 40.0

Config.MaxReapplyPer10s = 20
Config.BackoffMs = 15000
Config.MaxBackoffMs = 300000

Config.ServerRecheckMinutes = 1
Config.SireTable = 'sirevlc_horses_v3'

Config.Debug = false
Config.DebugCommand = 'horselook'

Config.Advanced = {
    FreshMs = 3000,
    FreshRange = 60.0,
    NewHorseFastMs = 20000,
    FastCheckMs = 250,
    RecheckMs = 5000,
    SettleMs = 250,
    SettleMaxMs = 1500,
    LateDressMs = 3000,
    HotMs = 20000,
    HotWatchMs = 100,
    PoolFrames = 2,
    SentinelFrames = 2,
    MaxFirstChecksPerFrame = 40,
    MaxChecksPerFrame = 12,
    MaxSettlePerFrame = 6,
    MaxApplyPerFrame = 2,
    MaxWatchPerFrame = 4,
    MaxSentinelPerFrame = 12,
    RecheckRequestMs = 10000,
    RecheckRequestsPerMin = 6,
    RecheckRepeatMs = 30000,
    RecheckRepeatForMs = 600000,
    RecheckOnCall = true,
    MaskBuckets = 32,
    ServerChunk = 100,
    ServerRequestsPerMin = 10,
}
