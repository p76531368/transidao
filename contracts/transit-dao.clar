;; Transit DAO Contract
;; Decentralized governance and funding management for public transit systems

;; Error constants
(define-constant ERR_UNAUTHORIZED (err u1001))
(define-constant ERR_INSUFFICIENT_FUNDS (err u1002))
(define-constant ERR_PROPOSAL_NOT_FOUND (err u1003))
(define-constant ERR_VOTING_ENDED (err u1004))
(define-constant ERR_VOTING_ACTIVE (err u1005))
(define-constant ERR_ALREADY_VOTED (err u1006))
(define-constant ERR_MEMBER_NOT_FOUND (err u1007))
(define-constant ERR_INSUFFICIENT_STAKE (err u1008))
(define-constant ERR_PROPOSAL_EXECUTED (err u1009))
(define-constant ERR_QUORUM_NOT_MET (err u1010))

;; Proposal status constants
(define-constant PROPOSAL_ACTIVE u1)
(define-constant PROPOSAL_PASSED u2)
(define-constant PROPOSAL_REJECTED u3)
(define-constant PROPOSAL_EXECUTED u4)

;; Proposal type constants
(define-constant PROPOSAL_FUNDING u1)
(define-constant PROPOSAL_POLICY u2)
(define-constant PROPOSAL_INFRASTRUCTURE u3)
(define-constant PROPOSAL_EMERGENCY u4)

;; Governance parameters
(define-constant VOTING_PERIOD u144) ;; ~24 hours in blocks
(define-constant QUORUM_THRESHOLD u30) ;; 30% participation required
(define-constant MINIMUM_STAKE u1000000) ;; 1 STX minimum stake
(define-constant EXECUTION_DELAY u72) ;; ~12 hours delay before execution

;; Data variables
(define-data-var dao-admin principal tx-sender)
(define-data-var treasury-balance uint u0)
(define-data-var total-members uint u0)
(define-data-var proposal-counter uint u0)
(define-data-var total-voting-power uint u0)

;; Data maps
(define-map dao-members principal {
    stake: uint,
    voting-power: uint,
    join-block: uint,
    proposals-created: uint,
    votes-cast: uint
})

(define-map proposals uint {
    proposer: principal,
    title: (string-ascii 100),
    description: (string-ascii 500),
    proposal-type: uint,
    funding-amount: uint,
    recipient: (optional principal),
    voting-start: uint,
    voting-end: uint,
    votes-for: uint,
    votes-against: uint,
    total-voters: uint,
    status: uint,
    executed-at: (optional uint)
})

(define-map member-votes (tuple (proposal-id uint) (voter principal)) {
    vote: bool,
    voting-power: uint,
    cast-at: uint
})

(define-map proposal-funding-history uint {
    amount-requested: uint,
    amount-approved: uint,
    disbursed: bool,
    disbursement-block: (optional uint)
})

;; Private functions

(define-private (is-dao-member (user principal))
    (is-some (map-get? dao-members user))
)

(define-private (calculate-voting-power (stake uint) (participation-bonus uint))
    (+ stake (/ (* stake participation-bonus) u100))
)

(define-private (has-quorum (proposal-id uint))
    (let (
        (proposal (unwrap-panic (map-get? proposals proposal-id)))
        (total-votes (get total-voters proposal))
        (required-votes (/ (* (var-get total-members) QUORUM_THRESHOLD) u100))
    )
        (>= total-votes required-votes)
    )
)

(define-private (is-proposal-passed (proposal-id uint))
    (let (
        (proposal (unwrap-panic (map-get? proposals proposal-id)))
    )
        (> (get votes-for proposal) (get votes-against proposal))
    )
)

;; Public functions

;; Initialize DAO
(define-public (initialize-dao)
    (begin
        (asserts! (is-eq tx-sender (var-get dao-admin)) ERR_UNAUTHORIZED)
        (try! (join-dao u10000000)) ;; Admin joins with 10 STX stake
        (ok true)
    )
)

;; Join DAO by staking STX
(define-public (join-dao (stake-amount uint))
    (let (
        (current-member (map-get? dao-members tx-sender))
        (participation-bonus (if (is-some current-member) u10 u0))
        (voting-power (calculate-voting-power stake-amount participation-bonus))
    )
        (asserts! (>= stake-amount MINIMUM_STAKE) ERR_INSUFFICIENT_STAKE)
        (try! (stx-transfer? stake-amount tx-sender (as-contract tx-sender)))
        
        (map-set dao-members tx-sender {
            stake: stake-amount,
            voting-power: voting-power,
            join-block: stacks-block-height,
            proposals-created: u0,
            votes-cast: u0
        })
        
        (var-set treasury-balance (+ (var-get treasury-balance) stake-amount))
        (var-set total-members (+ (var-get total-members) u1))
        (var-set total-voting-power (+ (var-get total-voting-power) voting-power))
        
        (print {
            event: "member-joined",
            member: tx-sender,
            stake: stake-amount,
            voting-power: voting-power
        })
        
        (ok true)
    )
)

;; Create a new proposal
(define-public (create-proposal 
    (title (string-ascii 100))
    (description (string-ascii 500))
    (proposal-type uint)
    (funding-amount uint)
    (recipient (optional principal))
)
    (let (
        (proposal-id (+ (var-get proposal-counter) u1))
        (member-data (unwrap! (map-get? dao-members tx-sender) ERR_MEMBER_NOT_FOUND))
        (voting-start (+ stacks-block-height u10)) ;; 10 block delay
        (voting-end (+ voting-start VOTING_PERIOD))
    )
        (asserts! (is-dao-member tx-sender) ERR_MEMBER_NOT_FOUND)
        (asserts! (<= funding-amount (var-get treasury-balance)) ERR_INSUFFICIENT_FUNDS)
        
        (map-set proposals proposal-id {
            proposer: tx-sender,
            title: title,
            description: description,
            proposal-type: proposal-type,
            funding-amount: funding-amount,
            recipient: recipient,
            voting-start: voting-start,
            voting-end: voting-end,
            votes-for: u0,
            votes-against: u0,
            total-voters: u0,
            status: PROPOSAL_ACTIVE,
            executed-at: none
        })
        
        (if (> funding-amount u0)
            (map-set proposal-funding-history proposal-id {
                amount-requested: funding-amount,
                amount-approved: u0,
                disbursed: false,
                disbursement-block: none
            })
            true
        )
        
        ;; Update member stats
        (map-set dao-members tx-sender 
            (merge member-data {
                proposals-created: (+ (get proposals-created member-data) u1)
            })
        )
        
        (var-set proposal-counter proposal-id)
        
        (print {
            event: "proposal-created",
            proposal-id: proposal-id,
            proposer: tx-sender,
            title: title,
            funding-amount: funding-amount
        })
        
        (ok proposal-id)
    )
)

;; Vote on a proposal
(define-public (vote-on-proposal (proposal-id uint) (vote-for bool))
    (let (
        (proposal (unwrap! (map-get? proposals proposal-id) ERR_PROPOSAL_NOT_FOUND))
        (member-data (unwrap! (map-get? dao-members tx-sender) ERR_MEMBER_NOT_FOUND))
        (vote-key (tuple (proposal-id proposal-id) (voter tx-sender)))
        (voting-power (get voting-power member-data))
    )
        (asserts! (is-dao-member tx-sender) ERR_MEMBER_NOT_FOUND)
        (asserts! (>= stacks-block-height (get voting-start proposal)) ERR_VOTING_ENDED)
        (asserts! (<= stacks-block-height (get voting-end proposal)) ERR_VOTING_ENDED)
        (asserts! (is-none (map-get? member-votes vote-key)) ERR_ALREADY_VOTED)
        
        ;; Record the vote
        (map-set member-votes vote-key {
            vote: vote-for,
            voting-power: voting-power,
            cast-at: stacks-block-height
        })
        
        ;; Update proposal vote counts
        (map-set proposals proposal-id 
            (merge proposal {
                votes-for: (if vote-for 
                    (+ (get votes-for proposal) voting-power) 
                    (get votes-for proposal)),
                votes-against: (if vote-for 
                    (get votes-against proposal)
                    (+ (get votes-against proposal) voting-power)),
                total-voters: (+ (get total-voters proposal) u1)
            })
        )
        
        ;; Update member stats
        (map-set dao-members tx-sender 
            (merge member-data {
                votes-cast: (+ (get votes-cast member-data) u1)
            })
        )
        
        (print {
            event: "vote-cast",
            proposal-id: proposal-id,
            voter: tx-sender,
            vote-for: vote-for,
            voting-power: voting-power
        })
        
        (ok true)
    )
)

;; Execute a passed proposal
(define-public (execute-proposal (proposal-id uint))
    (let (
        (proposal (unwrap! (map-get? proposals proposal-id) ERR_PROPOSAL_NOT_FOUND))
    )
        (asserts! (> stacks-block-height (get voting-end proposal)) ERR_VOTING_ACTIVE)
        (asserts! (not (is-eq (get status proposal) PROPOSAL_EXECUTED)) ERR_PROPOSAL_EXECUTED)
        (asserts! (has-quorum proposal-id) ERR_QUORUM_NOT_MET)
        
        (if (is-proposal-passed proposal-id)
            (begin
                ;; Mark proposal as passed
                (map-set proposals proposal-id 
                    (merge proposal {
                        status: PROPOSAL_EXECUTED,
                        executed-at: (some stacks-block-height)
                    })
                )
                
                ;; Handle funding if requested
                (if (> (get funding-amount proposal) u0)
                    (match (get recipient proposal)
                        recipient-addr (begin
                            (try! (as-contract (stx-transfer? 
                                (get funding-amount proposal) 
                                tx-sender 
                                recipient-addr)))
                            (var-set treasury-balance 
                                (- (var-get treasury-balance) (get funding-amount proposal)))
                            (map-set proposal-funding-history proposal-id {
                                amount-requested: (get funding-amount proposal),
                                amount-approved: (get funding-amount proposal),
                                disbursed: true,
                                disbursement-block: (some stacks-block-height)
                            })
                            true
                        )
                        true
                    )
                    true
                )
                
                (print {
                    event: "proposal-executed",
                    proposal-id: proposal-id,
                    funding-amount: (get funding-amount proposal)
                })
                
                (ok true)
            )
            ;; Proposal failed
            (begin
                (map-set proposals proposal-id 
                    (merge proposal {
                        status: PROPOSAL_REJECTED
                    })
                )
                (ok false)
            )
        )
    )
)

;; Read-only functions

(define-read-only (get-member-info (member principal))
    (map-get? dao-members member)
)

(define-read-only (get-proposal (proposal-id uint))
    (map-get? proposals proposal-id)
)

(define-read-only (get-vote (proposal-id uint) (voter principal))
    (map-get? member-votes (tuple (proposal-id proposal-id) (voter voter)))
)

(define-read-only (get-treasury-balance)
    (var-get treasury-balance)
)

(define-read-only (get-total-members)
    (var-get total-members)
)

(define-read-only (get-proposal-count)
    (var-get proposal-counter)
)

(define-read-only (get-dao-stats)
    {
        treasury-balance: (var-get treasury-balance),
        total-members: (var-get total-members),
        total-proposals: (var-get proposal-counter),
        total-voting-power: (var-get total-voting-power)
    }
)
