tolk 1.5

enum Errors {
    // Standard TEP-74 / TVM conventions
    BalanceError = 47
    NotEnoughGas = 48
    InvalidMessage = 49
    InvalidOp = 72
    NotOwner = 73
    NotValidWallet = 74
    WrongWorkchain = 333

    // Rug DEX specific errors (200..299)
    NotAuthorized = 200
    AlreadyInitialized = 201
    NotInitialized = 202
    FactoryPaused = 203
    InvalidTier = 204
    InvalidSeedAmount = 205
    PoolNotTrading = 206
    PoolNotGraduating = 207
    DeadlineExpired = 208
    SlippageExceeded = 209
    AmountTooSmall = 210
    InFlightOpPending = 211
    TransfersLockedPreGraduation = 212
    BurnDisabledPreGraduation = 213
    NotGraduated = 214
    InvalidReserveInvariant = 215
    InsufficientPoolCapacity = 216
    NoRewardsAvailable = 217
    NoRefundAvailable = 218
    PermanentLockViolation = 219
    InvalidDeDustSender = 220
    InvalidAmount = 221
}
