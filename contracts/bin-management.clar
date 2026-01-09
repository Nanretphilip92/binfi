;; BinFi Smart Waste Management System
;; A comprehensive IoT-enabled waste management platform with token rewards

;; ====================
;; CONSTANTS & ERRORS  
;; ====================

;; Contract constants
(define-constant contract-owner tx-sender)
(define-constant token-name "BinFi Token")
(define-constant token-symbol "BINF")
(define-constant token-decimals u6)

;; Reward constants
(define-constant base-disposal-reward u10000000) ;; 10 BINF tokens (with 6 decimals)
(define-constant recycling-bonus u15000000) ;; 15 BINF tokens
(define-constant collection-reward-base u50000000) ;; 50 BINF tokens
(define-constant collection-reward-max u200000000) ;; 200 BINF tokens

;; Bin capacity constants
(define-constant bin-capacity-threshold u80) ;; 80% full triggers collection
(define-constant max-bin-capacity u100)

;; Error codes
(define-constant err-owner-only (err u100))
(define-constant err-not-authorized (err u101))
(define-constant err-bin-not-found (err u102))
(define-constant err-bin-already-exists (err u103))
(define-constant err-invalid-capacity (err u104))
(define-constant err-bin-not-ready (err u105))
(define-constant err-insufficient-balance (err u106))
(define-constant err-invalid-waste-type (err u107))
(define-constant err-collection-not-needed (err u108))
(define-constant err-user-not-found (err u109))
(define-constant err-proposal-not-found (err u110))
(define-constant err-voting-ended (err u111))
(define-constant err-proposal-not-approved (err u112))

;; ====================
;; DATA STRUCTURES
;; ====================

;; Define the BINF fungible token
(define-fungible-token binfi-token)

;; Smart bin data structure
(define-map smart-bins
    { bin-id: uint }
    {
        location: (string-ascii 100),
        owner: principal,
        capacity: uint,
        current-fill: uint,
        waste-type: (string-ascii 20),
        last-collection: uint,
        total-collections: uint,
        is-active: bool,
        iot-device-id: (string-ascii 50),
        created-at: uint
    }
)

;; User profile and statistics
(define-map user-profiles
    { user: principal }
    {
        total-disposals: uint,
        total-rewards: uint,
        recycling-count: uint,
        carbon-credits: uint,
        reputation-score: uint,
        is-collector: bool,
        collections-completed: uint,
        joined-at: uint
    }
)

;; Waste disposal records
(define-map disposal-records
    { disposal-id: uint }
    {
        user: principal,
        bin-id: uint,
        waste-type: (string-ascii 20),
        weight: uint,
        timestamp: uint,
        reward-amount: uint,
        is-recycling: bool,
        verified: bool
    }
)

;; Collection scheduling
(define-map collection-schedule
    { collection-id: uint }
    {
        bin-id: uint,
        scheduled-time: uint,
        assigned-collector: (optional principal),
        status: (string-ascii 20),
        priority-level: uint,
        estimated-reward: uint,
        created-at: uint
    }
)

;; Governance proposals
(define-map governance-proposals
    { proposal-id: uint }
    {
        proposer: principal,
        title: (string-ascii 100),
        description: (string-ascii 500),
        votes-for: uint,
        votes-against: uint,
        voting-ends: uint,
        is-executed: bool,
        created-at: uint
    }
)

;; User votes on proposals
(define-map proposal-votes
    { proposal-id: uint, voter: principal }
    { vote: bool, voting-power: uint }
)

;; Global counters
(define-data-var next-bin-id uint u1)
(define-data-var next-disposal-id uint u1)
(define-data-var next-collection-id uint u1)
(define-data-var next-proposal-id uint u1)
(define-data-var total-bins uint u0)
(define-data-var total-users uint u0)
(define-data-var total-waste-collected uint u0)
(define-data-var total-carbon-credits uint u0)

;; ====================
;; TOKEN FUNCTIONS
;; ====================

;; Transfer tokens between users
(define-public (transfer (amount uint) (from principal) (to principal) (memo (optional (buff 34))))
    (begin
        (asserts! (is-eq from tx-sender) err-not-authorized)
        (ft-transfer? binfi-token amount from to)
    )
)

;; Mint new tokens (owner only)
(define-public (mint (recipient principal) (amount uint))
    (begin
        (asserts! (is-eq tx-sender contract-owner) err-owner-only)
        (ft-mint? binfi-token amount recipient)
    )
)

;; ====================
;; BIN MANAGEMENT
;; ====================

;; Register a new smart waste bin
(define-public (register-bin (location (string-ascii 100)) (waste-type (string-ascii 20)) (iot-device-id (string-ascii 50)))
    (let
        (
            (bin-id (var-get next-bin-id))
            (current-time (unwrap-panic (get-stacks-block-info? time (- stacks-block-height u1))))
        )
        (asserts! (is-none (map-get? smart-bins { bin-id: bin-id })) err-bin-already-exists)
        
        (map-set smart-bins
            { bin-id: bin-id }
            {
                location: location,
                owner: tx-sender,
                capacity: max-bin-capacity,
                current-fill: u0,
                waste-type: waste-type,
                last-collection: current-time,
                total-collections: u0,
                is-active: true,
                iot-device-id: iot-device-id,
                created-at: current-time
            }
        )
        
        (var-set next-bin-id (+ bin-id u1))
        (var-set total-bins (+ (var-get total-bins) u1))
        
        (ok bin-id)
    )
)

;; Update bin fill level (from IoT sensors)
(define-public (update-bin-status (bin-id uint) (current-fill uint) (iot-device-id (string-ascii 50)))
    (let
        (
            (bin-info (unwrap! (map-get? smart-bins { bin-id: bin-id }) err-bin-not-found))
        )
        (asserts! (is-eq (get iot-device-id bin-info) iot-device-id) err-not-authorized)
        (asserts! (<= current-fill max-bin-capacity) err-invalid-capacity)
        
        (map-set smart-bins
            { bin-id: bin-id }
            (merge bin-info { current-fill: current-fill })
        )
        
        ;; Auto-schedule collection if bin is nearly full
        (if (>= current-fill bin-capacity-threshold)
            (begin
                (try! (schedule-collection bin-id))
                (ok true)
            )
            (ok true)
        )
    )
)

;; ====================
;; WASTE DISPOSAL
;; ====================

;; Record waste disposal and distribute rewards
(define-public (dispose-waste (bin-id uint) (weight uint) (waste-type (string-ascii 20)) (is-recycling bool))
    (let
        (
            (disposal-id (var-get next-disposal-id))
            (bin-info (unwrap! (map-get? smart-bins { bin-id: bin-id }) err-bin-not-found))
            (current-time (unwrap-panic (get-stacks-block-info? time (- stacks-block-height u1))))
            (reward-amount (if is-recycling recycling-bonus base-disposal-reward))
            (user-profile (default-to 
                {
                    total-disposals: u0,
                    total-rewards: u0,
                    recycling-count: u0,
                    carbon-credits: u0,
                    reputation-score: u0,
                    is-collector: false,
                    collections-completed: u0,
                    joined-at: current-time
                }
                (map-get? user-profiles { user: tx-sender })
            ))
        )
        (asserts! (get is-active bin-info) err-bin-not-ready)
        
        ;; Record the disposal
        (map-set disposal-records
            { disposal-id: disposal-id }
            {
                user: tx-sender,
                bin-id: bin-id,
                waste-type: waste-type,
                weight: weight,
                timestamp: current-time,
                reward-amount: reward-amount,
                is-recycling: is-recycling,
                verified: true
            }
        )
        
        ;; Update user profile
        (map-set user-profiles
            { user: tx-sender }
            {
                total-disposals: (+ (get total-disposals user-profile) u1),
                total-rewards: (+ (get total-rewards user-profile) reward-amount),
                recycling-count: (if is-recycling (+ (get recycling-count user-profile) u1) (get recycling-count user-profile)),
                carbon-credits: (+ (get carbon-credits user-profile) (if is-recycling u5 u2)),
                reputation-score: (+ (get reputation-score user-profile) u10),
                is-collector: (get is-collector user-profile),
                collections-completed: (get collections-completed user-profile),
                joined-at: (get joined-at user-profile)
            }
        )
        
        ;; Mint reward tokens
        (unwrap! (ft-mint? binfi-token reward-amount tx-sender) err-insufficient-balance)
        
        (var-set next-disposal-id (+ disposal-id u1))
        (var-set total-waste-collected (+ (var-get total-waste-collected) weight))
        (var-set total-carbon-credits (+ (var-get total-carbon-credits) (if is-recycling u5 u2)))
        
        (ok disposal-id)
    )
)

;; ====================
;; COLLECTION MANAGEMENT
;; ====================

;; Schedule waste collection
(define-private (schedule-collection (bin-id uint))
    (let
        (
            (collection-id (var-get next-collection-id))
            (current-time (unwrap-panic (get-stacks-block-info? time (- stacks-block-height u1))))
            (bin-info (unwrap! (map-get? smart-bins { bin-id: bin-id }) err-bin-not-found))
            (priority (if (>= (get current-fill bin-info) u90) u3 (if (>= (get current-fill bin-info) u80) u2 u1)))
            (estimated-reward (+ collection-reward-base (* priority u25000000)))
        )
        (map-set collection-schedule
            { collection-id: collection-id }
            {
                bin-id: bin-id,
                scheduled-time: (+ current-time u3600), ;; Schedule 1 hour from now
                assigned-collector: none,
                status: "pending",
                priority-level: priority,
                estimated-reward: estimated-reward,
                created-at: current-time
            }
        )
        
        (var-set next-collection-id (+ collection-id u1))
        (ok collection-id)
    )
)

;; Assign collector to a scheduled collection
(define-public (assign-collection (collection-id uint))
    (let
        (
            (collection-info (unwrap! (map-get? collection-schedule { collection-id: collection-id }) err-bin-not-found))
            (user-profile (default-to 
                {
                    total-disposals: u0,
                    total-rewards: u0,
                    recycling-count: u0,
                    carbon-credits: u0,
                    reputation-score: u0,
                    is-collector: false,
                    collections-completed: u0,
                    joined-at: (unwrap-panic (get-stacks-block-info? time (- stacks-block-height u1)))
                }
                (map-get? user-profiles { user: tx-sender })
            ))
        )
        (asserts! (is-eq (get status collection-info) "pending") err-collection-not-needed)
        (asserts! (is-none (get assigned-collector collection-info)) err-not-authorized)
        
        ;; Mark user as collector if not already
        (map-set user-profiles
            { user: tx-sender }
            (merge user-profile { is-collector: true })
        )
        
        (map-set collection-schedule
            { collection-id: collection-id }
            (merge collection-info 
                {
                    assigned-collector: (some tx-sender),
                    status: "assigned"
                }
            )
        )
        
        (ok true)
    )
)

;; Complete waste collection
(define-public (complete-collection (collection-id uint) (actual-weight uint))
    (let
        (
            (collection-info (unwrap! (map-get? collection-schedule { collection-id: collection-id }) err-bin-not-found))
            (collector (unwrap! (get assigned-collector collection-info) err-not-authorized))
            (bin-info (unwrap! (map-get? smart-bins { bin-id: (get bin-id collection-info) }) err-bin-not-found))
            (current-time (unwrap-panic (get-stacks-block-info? time (- stacks-block-height u1))))
            (user-profile (unwrap! (map-get? user-profiles { user: collector }) err-user-not-found))
        )
        (asserts! (is-eq collector tx-sender) err-not-authorized)
        (asserts! (is-eq (get status collection-info) "assigned") err-not-authorized)
        
        ;; Update collection status
        (map-set collection-schedule
            { collection-id: collection-id }
            (merge collection-info { status: "completed" })
        )
        
        ;; Reset bin fill level
        (map-set smart-bins
            { bin-id: (get bin-id collection-info) }
            (merge bin-info 
                {
                    current-fill: u0,
                    last-collection: current-time,
                    total-collections: (+ (get total-collections bin-info) u1)
                }
            )
        )
        
        ;; Update collector profile and reward
        (map-set user-profiles
            { user: collector }
            (merge user-profile
                {
                    collections-completed: (+ (get collections-completed user-profile) u1),
                    total-rewards: (+ (get total-rewards user-profile) (get estimated-reward collection-info)),
                    reputation-score: (+ (get reputation-score user-profile) u50)
                }
            )
        )
        
        ;; Mint collection reward
        (unwrap! (ft-mint? binfi-token (get estimated-reward collection-info) collector) err-insufficient-balance)
        
        (ok true)
    )
)

;; ====================
;; GOVERNANCE FUNCTIONS
;; ====================

;; Create governance proposal
(define-public (create-proposal (title (string-ascii 100)) (description (string-ascii 500)))
    (let
        (
            (proposal-id (var-get next-proposal-id))
            (current-time (unwrap-panic (get-stacks-block-info? time (- stacks-block-height u1))))
            (user-balance (ft-get-balance binfi-token tx-sender))
        )
        (asserts! (>= user-balance u1000000) err-insufficient-balance) ;; Minimum 1 BINF to create proposal
        
        (map-set governance-proposals
            { proposal-id: proposal-id }
            {
                proposer: tx-sender,
                title: title,
                description: description,
                votes-for: u0,
                votes-against: u0,
                voting-ends: (+ current-time u604800), ;; 1 week voting period
                is-executed: false,
                created-at: current-time
            }
        )
        
        (var-set next-proposal-id (+ proposal-id u1))
        (ok proposal-id)
    )
)

;; Vote on governance proposal
(define-public (vote-proposal (proposal-id uint) (vote bool))
    (let
        (
            (proposal (unwrap! (map-get? governance-proposals { proposal-id: proposal-id }) err-proposal-not-found))
            (current-time (unwrap-panic (get-stacks-block-info? time (- stacks-block-height u1))))
            (voting-power (ft-get-balance binfi-token tx-sender))
        )
        (asserts! (< current-time (get voting-ends proposal)) err-voting-ended)
        (asserts! (> voting-power u0) err-insufficient-balance)
        (asserts! (is-none (map-get? proposal-votes { proposal-id: proposal-id, voter: tx-sender })) err-not-authorized)
        
        ;; Record the vote
        (map-set proposal-votes
            { proposal-id: proposal-id, voter: tx-sender }
            { vote: vote, voting-power: voting-power }
        )
        
        ;; Update proposal vote counts
        (if vote
            (map-set governance-proposals
                { proposal-id: proposal-id }
                (merge proposal { votes-for: (+ (get votes-for proposal) voting-power) })
            )
            (map-set governance-proposals
                { proposal-id: proposal-id }
                (merge proposal { votes-against: (+ (get votes-against proposal) voting-power) })
            )
        )
        
        (ok true)
    )
)

;; ====================
;; READ-ONLY FUNCTIONS
;; ====================

;; Token information
(define-read-only (get-name) (ok token-name))
(define-read-only (get-symbol) (ok token-symbol))
(define-read-only (get-decimals) (ok token-decimals))
(define-read-only (get-total-supply) (ok (ft-get-supply binfi-token)))
(define-read-only (get-token-uri) (ok none))
(define-read-only (get-balance (who principal)) (ok (ft-get-balance binfi-token who)))

;; Bin information
(define-read-only (get-bin-info (bin-id uint))
    (map-get? smart-bins { bin-id: bin-id })
)

;; User information
(define-read-only (get-user-profile (user principal))
    (map-get? user-profiles { user: user })
)

;; Collection information
(define-read-only (get-collection-info (collection-id uint))
    (map-get? collection-schedule { collection-id: collection-id })
)

;; Disposal information
(define-read-only (get-disposal-record (disposal-id uint))
    (map-get? disposal-records { disposal-id: disposal-id })
)

;; Proposal information
(define-read-only (get-proposal-info (proposal-id uint))
    (map-get? governance-proposals { proposal-id: proposal-id })
)

;; Global statistics
(define-read-only (get-global-stats)
    {
        total-bins: (var-get total-bins),
        total-users: (var-get total-users),
        total-waste-collected: (var-get total-waste-collected),
        total-carbon-credits: (var-get total-carbon-credits),
        next-bin-id: (var-get next-bin-id),
        next-disposal-id: (var-get next-disposal-id),
        next-collection-id: (var-get next-collection-id),
        next-proposal-id: (var-get next-proposal-id)
    }
)

