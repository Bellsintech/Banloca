;; Banloca - Skill-Sharing Network with Time Banking
;; A decentralized platform for bartering services using time credits as the medium of exchange
;; Novel DeFi primitive: Tokenized time economy with reputation-weighted settlements

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u100))
(define-constant err-not-found (err u101))
(define-constant err-unauthorized (err u102))
(define-constant err-invalid-amount (err u103))
(define-constant err-insufficient-balance (err u104))
(define-constant err-already-exists (err u105))
(define-constant err-expired (err u106))
(define-constant err-invalid-status (err u107))
(define-constant err-self-transaction (err u108))
(define-constant err-dispute-period (err u109))
(define-constant err-invalid-rating (err u110))
(define-constant err-already-rated (err u111))
(define-constant err-skill-not-verified (err u112))
(define-constant err-insufficient-reputation (err u113))
(define-constant err-marketplace-paused (err u114))

;; Time credit decimals (1 hour = 100 time credits for precision)
(define-constant time-credit-precision u100)
(define-constant min-reputation-score u50)
(define-constant max-reputation-score u1000)
(define-constant initial-time-credits u500) ;; 5 hours worth to bootstrap
(define-constant dispute-window u144) ;; ~1 day in blocks

;; Data Variables
(define-data-var marketplace-paused bool false)
(define-data-var total-time-exchanged uint u0)
(define-data-var total-transactions uint u0)
(define-data-var platform-fee-percentage uint u2) ;; 2% platform fee
(define-data-var dispute-resolver principal contract-owner)

;; Data Maps

;; User profiles with time banking accounts
(define-map user-profiles
    principal
    {
        time-credits: uint,
        reputation-score: uint,
        total-hours-provided: uint,
        total-hours-received: uint,
        member-since: uint,
        is-verified: bool
    }
)

;; Skills catalog with verification status
(define-map user-skills
    {user: principal, skill-id: uint}
    {
        skill-name: (string-ascii 50),
        category: (string-ascii 30),
        hourly-rate: uint, ;; in time credits
        is-verified: bool,
        verification-level: uint, ;; 0=unverified, 1=peer, 2=expert, 3=platform
        total-bookings: uint,
        average-rating: uint
    }
)

(define-map skill-counter principal uint)

;; Service exchange transactions
(define-map transactions
    uint
    {
        provider: principal,
        receiver: principal,
        skill-id: uint,
        time-credits: uint,
        actual-hours: uint,
        status: (string-ascii 20), ;; "pending", "completed", "disputed", "cancelled"
        created-at: uint,
        completed-at: (optional uint),
        escrow-locked: bool,
        metadata: (string-ascii 200)
    }
)

(define-map transaction-ratings
    uint
    {
        provider-rating: (optional uint),
        receiver-rating: (optional uint),
        provider-review: (optional (string-ascii 500)),
        receiver-review: (optional (string-ascii 500))
    }
)

;; Escrow for pending transactions
(define-map transaction-escrow
    uint
    {
        amount: uint,
        locked-at: uint,
        release-after: uint
    }
)

;; Disputes and arbitration
(define-map disputes
    uint
    {
        transaction-id: uint,
        initiated-by: principal,
        reason: (string-ascii 500),
        status: (string-ascii 20),
        resolution: (optional (string-ascii 500)),
        resolved-at: (optional uint)
    }
)

(define-data-var transaction-nonce uint u0)
(define-data-var dispute-nonce uint u0)

;; Reputation boost endorsements
(define-map endorsements
    {endorser: principal, endorsed: principal, skill-id: uint}
    {
        weight: uint,
        timestamp: uint,
        comment: (string-ascii 200)
    }
)

;; Read-only functions

(define-read-only (get-user-profile (user principal))
    (ok (map-get? user-profiles user))
)

(define-read-only (get-user-skill (user principal) (skill-id uint))
    (ok (map-get? user-skills {user: user, skill-id: skill-id}))
)

(define-read-only (get-transaction (tx-id uint))
    (ok (map-get? transactions tx-id))
)

(define-read-only (get-transaction-rating (tx-id uint))
    (ok (map-get? transaction-ratings tx-id))
)

(define-read-only (get-dispute (dispute-id uint))
    (ok (map-get? disputes dispute-id))
)

(define-read-only (get-platform-stats)
    (ok {
        total-time-exchanged: (var-get total-time-exchanged),
        total-transactions: (var-get total-transactions),
        platform-fee: (var-get platform-fee-percentage),
        marketplace-paused: (var-get marketplace-paused)
    })
)

(define-read-only (calculate-time-credits (hours uint))
    (ok (* hours time-credit-precision))
)

(define-read-only (get-endorsement (endorser principal) (endorsed principal) (skill-id uint))
    (ok (map-get? endorsements {endorser: endorser, endorsed: endorsed, skill-id: skill-id}))
)

;; Public functions

;; Register new user with initial time credit allocation
(define-public (register-user)
    (let
        (
            (existing-profile (map-get? user-profiles tx-sender))
        )
        (asserts! (is-none existing-profile) err-already-exists)
        (asserts! (not (var-get marketplace-paused)) err-marketplace-paused)
        
        (map-set user-profiles tx-sender {
            time-credits: initial-time-credits,
            reputation-score: u100,
            total-hours-provided: u0,
            total-hours-received: u0,
            member-since: stacks-block-height,
            is-verified: false
        })
        
        (ok true)
    )
)

;; Add a skill to user's profile
(define-public (add-skill 
    (skill-name (string-ascii 50))
    (category (string-ascii 30))
    (hourly-rate uint))
    (let
        (
            (user-profile (unwrap! (map-get? user-profiles tx-sender) err-not-found))
            (current-skill-count (default-to u0 (map-get? skill-counter tx-sender)))
            (new-skill-id (+ current-skill-count u1))
        )
        (asserts! (> hourly-rate u0) err-invalid-amount)
        (asserts! (not (var-get marketplace-paused)) err-marketplace-paused)
        
        (map-set user-skills 
            {user: tx-sender, skill-id: new-skill-id}
            {
                skill-name: skill-name,
                category: category,
                hourly-rate: hourly-rate,
                is-verified: false,
                verification-level: u0,
                total-bookings: u0,
                average-rating: u0
            }
        )
        
        (map-set skill-counter tx-sender new-skill-id)
        (ok new-skill-id)
    )
)

;; Request service exchange with escrow
(define-public (request-service 
    (provider principal)
    (skill-id uint)
    (hours uint)
    (metadata (string-ascii 200)))
    (let
        (
            (receiver-profile (unwrap! (map-get? user-profiles tx-sender) err-not-found))
            (provider-profile (unwrap! (map-get? user-profiles provider) err-not-found))
            (skill (unwrap! (map-get? user-skills {user: provider, skill-id: skill-id}) err-not-found))
            (time-credits-needed (* hours (get hourly-rate skill)))
            (platform-fee (/ (* time-credits-needed (var-get platform-fee-percentage)) u100))
            (total-cost (+ time-credits-needed platform-fee))
            (tx-id (+ (var-get transaction-nonce) u1))
        )
        (asserts! (not (is-eq tx-sender provider)) err-self-transaction)
        (asserts! (>= (get time-credits receiver-profile) total-cost) err-insufficient-balance)
        (asserts! (not (var-get marketplace-paused)) err-marketplace-paused)
        (asserts! (>= (get reputation-score provider-profile) min-reputation-score) err-insufficient-reputation)
        
        ;; Lock time credits in escrow
        (map-set user-profiles tx-sender
            (merge receiver-profile {time-credits: (- (get time-credits receiver-profile) total-cost)})
        )
        
        (map-set transaction-escrow tx-id {
            amount: time-credits-needed,
            locked-at: stacks-block-height,
            release-after: (+ stacks-block-height dispute-window)
        })
        
        (map-set transactions tx-id {
            provider: provider,
            receiver: tx-sender,
            skill-id: skill-id,
            time-credits: time-credits-needed,
            actual-hours: hours,
            status: "pending",
            created-at: stacks-block-height,
            completed-at: none,
            escrow-locked: true,
            metadata: metadata
        })
        
        (var-set transaction-nonce tx-id)
        (ok tx-id)
    )
)

;; Complete service and release escrow
(define-public (complete-service (tx-id uint))
    (let
        (
            (transaction (unwrap! (map-get? transactions tx-id) err-not-found))
            (provider-profile (unwrap! (map-get? user-profiles (get provider transaction)) err-not-found))
            (escrow (unwrap! (map-get? transaction-escrow tx-id) err-not-found))
        )
        (asserts! (is-eq tx-sender (get provider transaction)) err-unauthorized)
        (asserts! (is-eq (get status transaction) "pending") err-invalid-status)
        (asserts! (get escrow-locked transaction) err-invalid-status)
        
        ;; Release escrow to provider
        (map-set user-profiles (get provider transaction)
            (merge provider-profile {
                time-credits: (+ (get time-credits provider-profile) (get amount escrow)),
                total-hours-provided: (+ (get total-hours-provided provider-profile) (get actual-hours transaction))
            })
        )
        
        ;; Update receiver stats
        (let ((receiver-profile (unwrap! (map-get? user-profiles (get receiver transaction)) err-not-found)))
            (map-set user-profiles (get receiver transaction)
                (merge receiver-profile {
                    total-hours-received: (+ (get total-hours-received receiver-profile) (get actual-hours transaction))
                })
            )
        )
        
        ;; Update transaction
        (map-set transactions tx-id
            (merge transaction {
                status: "completed",
                completed-at: (some stacks-block-height),
                escrow-locked: false
            })
        )
        
        ;; Update skill stats
        (let ((skill (unwrap! (map-get? user-skills {user: (get provider transaction), skill-id: (get skill-id transaction)}) err-not-found)))
            (map-set user-skills {user: (get provider transaction), skill-id: (get skill-id transaction)}
                (merge skill {total-bookings: (+ (get total-bookings skill) u1)})
            )
        )
        
        ;; Update platform stats
        (var-set total-time-exchanged (+ (var-get total-time-exchanged) (get actual-hours transaction)))
        (var-set total-transactions (+ (var-get total-transactions) u1))
        
        (ok true)
    )
)

;; Rate completed transaction
(define-public (rate-transaction 
    (tx-id uint)
    (rating uint)
    (review (string-ascii 500)))
    (let
        (
            (transaction (unwrap! (map-get? transactions tx-id) err-not-found))
            (existing-ratings (default-to 
                {provider-rating: none, receiver-rating: none, provider-review: none, receiver-review: none}
                (map-get? transaction-ratings tx-id)))
            (is-provider (is-eq tx-sender (get provider transaction)))
            (is-receiver (is-eq tx-sender (get receiver transaction)))
        )
        (asserts! (is-eq (get status transaction) "completed") err-invalid-status)
        (asserts! (or is-provider is-receiver) err-unauthorized)
        (asserts! (and (>= rating u1) (<= rating u5)) err-invalid-rating)
        
        (if is-provider
            (begin
                (asserts! (is-none (get provider-rating existing-ratings)) err-already-rated)
                (map-set transaction-ratings tx-id
                    (merge existing-ratings {
                        provider-rating: (some rating),
                        provider-review: (some review)
                    })
                )
                (try! (update-reputation (get receiver transaction) rating))
            )
            (begin
                (asserts! (is-none (get receiver-rating existing-ratings)) err-already-rated)
                (map-set transaction-ratings tx-id
                    (merge existing-ratings {
                        receiver-rating: (some rating),
                        receiver-review: (some review)
                    })
                )
                (try! (update-reputation (get provider transaction) rating))
                (try! (update-skill-rating (get provider transaction) (get skill-id transaction) rating))
            )
        )
        
        (ok true)
    )
)

;; Endorse another user's skill
(define-public (endorse-skill
    (endorsed principal)
    (skill-id uint)
    (weight uint)
    (comment (string-ascii 200)))
    (let
        (
            (endorser-profile (unwrap! (map-get? user-profiles tx-sender) err-not-found))
            (endorsed-profile (unwrap! (map-get? user-profiles endorsed) err-not-found))
            (skill (unwrap! (map-get? user-skills {user: endorsed, skill-id: skill-id}) err-not-found))
        )
        (asserts! (not (is-eq tx-sender endorsed)) err-self-transaction)
        (asserts! (and (>= weight u1) (<= weight u5)) err-invalid-rating)
        (asserts! (>= (get reputation-score endorser-profile) u200) err-insufficient-reputation)
        
        (map-set endorsements {endorser: tx-sender, endorsed: endorsed, skill-id: skill-id}
            {
                weight: weight,
                timestamp: stacks-block-height,
                comment: comment
            }
        )
        
        (ok true)
    )
)

;; Open dispute
(define-public (open-dispute
    (tx-id uint)
    (reason (string-ascii 500)))
    (let
        (
            (transaction (unwrap! (map-get? transactions tx-id) err-not-found))
            (dispute-id (+ (var-get dispute-nonce) u1))
            (is-party (or 
                (is-eq tx-sender (get provider transaction))
                (is-eq tx-sender (get receiver transaction))))
        )
        (asserts! is-party err-unauthorized)
        (asserts! (is-eq (get status transaction) "completed") err-invalid-status)
        (asserts! (< stacks-block-height (+ (unwrap! (get completed-at transaction) err-invalid-status) dispute-window)) err-dispute-period)
        
        (map-set disputes dispute-id {
            transaction-id: tx-id,
            initiated-by: tx-sender,
            reason: reason,
            status: "open",
            resolution: none,
            resolved-at: none
        })
        
        (map-set transactions tx-id
            (merge transaction {status: "disputed"})
        )
        
        (var-set dispute-nonce dispute-id)
        (ok dispute-id)
    )
)

;; Admin functions

(define-public (resolve-dispute
    (dispute-id uint)
    (resolution (string-ascii 500))
    (refund-percentage uint))
    (let
        (
            (dispute (unwrap! (map-get? disputes dispute-id) err-not-found))
            (transaction (unwrap! (map-get? transactions (get transaction-id dispute)) err-not-found))
            (escrow (unwrap! (map-get? transaction-escrow (get transaction-id dispute)) err-not-found))
            (refund-amount (/ (* (get amount escrow) refund-percentage) u100))
            (provider-amount (- (get amount escrow) refund-amount))
        )
        (asserts! (is-eq tx-sender (var-get dispute-resolver)) err-owner-only)
        (asserts! (is-eq (get status dispute) "open") err-invalid-status)
        (asserts! (<= refund-percentage u100) err-invalid-amount)
        
        ;; Distribute funds based on resolution
        (if (> refund-amount u0)
            (let ((receiver-profile (unwrap! (map-get? user-profiles (get receiver transaction)) err-not-found)))
                (map-set user-profiles (get receiver transaction)
                    (merge receiver-profile {time-credits: (+ (get time-credits receiver-profile) refund-amount)})
                )
            )
            true
        )
        
        (if (> provider-amount u0)
            (let ((provider-profile (unwrap! (map-get? user-profiles (get provider transaction)) err-not-found)))
                (map-set user-profiles (get provider transaction)
                    (merge provider-profile {time-credits: (+ (get time-credits provider-profile) provider-amount)})
                )
            )
            true
        )
        
        (map-set disputes dispute-id
            (merge dispute {
                status: "resolved",
                resolution: (some resolution),
                resolved-at: (some stacks-block-height)
            })
        )
        
        (ok true)
    )
)

(define-public (verify-user (user principal))
    (let
        (
            (profile (unwrap! (map-get? user-profiles user) err-not-found))
        )
        (asserts! (is-eq tx-sender contract-owner) err-owner-only)
        
        (map-set user-profiles user
            (merge profile {is-verified: true})
        )
        (ok true)
    )
)

(define-public (verify-skill (user principal) (skill-id uint) (verification-level uint))
    (let
        (
            (skill (unwrap! (map-get? user-skills {user: user, skill-id: skill-id}) err-not-found))
        )
        (asserts! (is-eq tx-sender contract-owner) err-owner-only)
        (asserts! (<= verification-level u3) err-invalid-amount)
        
        (map-set user-skills {user: user, skill-id: skill-id}
            (merge skill {
                is-verified: true,
                verification-level: verification-level
            })
        )
        (ok true)
    )
)

(define-public (set-platform-fee (new-fee uint))
    (begin
        (asserts! (is-eq tx-sender contract-owner) err-owner-only)
        (asserts! (<= new-fee u10) err-invalid-amount)
        (var-set platform-fee-percentage new-fee)
        (ok true)
    )
)

(define-public (toggle-marketplace)
    (begin
        (asserts! (is-eq tx-sender contract-owner) err-owner-only)
        (var-set marketplace-paused (not (var-get marketplace-paused)))
        (ok (var-get marketplace-paused))
    )
)

(define-public (set-dispute-resolver (new-resolver principal))
    (begin
        (asserts! (is-eq tx-sender contract-owner) err-owner-only)
        (var-set dispute-resolver new-resolver)
        (ok true)
    )
)

;; Private functions

(define-private (update-reputation (user principal) (rating uint))
    (let
        (
            (profile (unwrap! (map-get? user-profiles user) err-not-found))
            (current-score (get reputation-score profile))
            (rating-impact (if (>= rating u3) u10 (- u0 u10)))
            (new-score (if (>= rating u3)
                (if (< current-score max-reputation-score)
                    (+ current-score rating-impact)
                    max-reputation-score)
                (if (> current-score min-reputation-score)
                    (- current-score (- u0 rating-impact))
                    min-reputation-score)))
        )
        (map-set user-profiles user
            (merge profile {reputation-score: new-score})
        )
        (ok true)
    )
)

(define-private (update-skill-rating (user principal) (skill-id uint) (rating uint))
    (let
        (
            (skill (unwrap! (map-get? user-skills {user: user, skill-id: skill-id}) err-not-found))
            (current-avg (get average-rating skill))
            (total-bookings (get total-bookings skill))
            (new-avg (if (is-eq current-avg u0)
                (* rating u100)
                (/ (+ (* current-avg total-bookings) (* rating u100)) (+ total-bookings u1))))
        )
        (map-set user-skills {user: user, skill-id: skill-id}
            (merge skill {average-rating: new-avg})
        )
        (ok true)
    )
)