;; Fare Management Contract
;; Citizen-managed fare systems for public transit with flexible pricing and payments

;; Error constants
(define-constant ERR_UNAUTHORIZED (err u2001))
(define-constant ERR_INSUFFICIENT_BALANCE (err u2002))
(define-constant ERR_INVALID_FARE_AMOUNT (err u2003))
(define-constant ERR_SUBSCRIPTION_NOT_FOUND (err u2004))
(define-constant ERR_SUBSCRIPTION_EXPIRED (err u2005))
(define-constant ERR_INVALID_ROUTE (err u2006))
(define-constant ERR_PAYMENT_FAILED (err u2007))
(define-constant ERR_ALREADY_HAS_SUBSCRIPTION (err u2008))
(define-constant ERR_INVALID_SUBSCRIPTION_TYPE (err u2009))

;; Fare type constants
(define-constant FARE_SINGLE_RIDE u1)
(define-constant FARE_DAILY_PASS u2)
(define-constant FARE_WEEKLY_PASS u3)
(define-constant FARE_MONTHLY_PASS u4)
(define-constant FARE_STUDENT_DISCOUNT u5)
(define-constant FARE_SENIOR_DISCOUNT u6)

;; Route type constants
(define-constant ROUTE_BUS u1)
(define-constant ROUTE_METRO u2)
(define-constant ROUTE_TRAM u3)
(define-constant ROUTE_EXPRESS u4)

;; Subscription status constants
(define-constant SUBSCRIPTION_ACTIVE u1)
(define-constant SUBSCRIPTION_EXPIRED u2)
(define-constant SUBSCRIPTION_SUSPENDED u3)

;; Data variables
(define-data-var fare-admin principal tx-sender)
(define-data-var base-fare uint u2000000) ;; 2 STX base fare
(define-data-var total-revenue uint u0)
(define-data-var total-rides uint u0)
(define-data-var subscription-counter uint u0)

;; Data maps
(define-map fare-rates uint {
    fare-type: uint,
    base-amount: uint,
    discount-percentage: uint,
    validity-blocks: uint,
    route-multiplier: uint
})

(define-map route-pricing uint {
    route-type: uint,
    route-name: (string-ascii 50),
    base-multiplier: uint,
    peak-multiplier: uint,
    off-peak-multiplier: uint,
    distance-factor: uint
})

(define-map user-balances principal {
    stx-balance: uint,
    ride-credits: uint,
    last-top-up: uint,
    total-spent: uint
})

(define-map user-subscriptions principal {
    subscription-id: uint,
    subscription-type: uint,
    start-block: uint,
    end-block: uint,
    rides-included: uint,
    rides-used: uint,
    status: uint,
    auto-renew: bool
})

(define-map subscription-plans uint {
    plan-name: (string-ascii 50),
    duration-blocks: uint,
    price: uint,
    rides-included: uint,
    route-access: (list 4 uint),
    transferable: bool
})

(define-map ride-history uint {
    rider: principal,
    route-id: uint,
    fare-paid: uint,
    payment-method: uint,
    ride-timestamp: uint,
    origin: (string-ascii 50),
    destination: (string-ascii 50)
})

(define-data-var ride-counter uint u0)

;; Private functions

(define-private (calculate-fare (route-id uint) (fare-type uint) (peak-time bool))
    (let (
        (route-info (unwrap-panic (map-get? route-pricing route-id)))
        (fare-info (unwrap-panic (map-get? fare-rates fare-type)))
        (base-amount (get base-amount fare-info))
        (route-multiplier (if peak-time 
            (get peak-multiplier route-info) 
            (get off-peak-multiplier route-info)))
        (discount (get discount-percentage fare-info))
    )
        (let (
            (multiplied-fare (/ (* base-amount route-multiplier) u100))
            (discounted-fare (- multiplied-fare (/ (* multiplied-fare discount) u100)))
        )
            discounted-fare
        )
    )
)

(define-private (is-peak-hour (current-block uint))
    ;; Simple peak hour logic - blocks 7-9 AM and 5-7 PM equivalent
    (let (
        (hour-block (mod current-block u144)) ;; Assuming ~144 blocks per day
    )
        (or 
            (and (>= hour-block u42) (<= hour-block u54)) ;; Morning peak
            (and (>= hour-block u102) (<= hour-block u114)) ;; Evening peak
        )
    )
)

(define-private (has-valid-subscription (user principal) (route-id uint))
    (match (map-get? user-subscriptions user)
        subscription (let (
            (plan (unwrap-panic (map-get? subscription-plans (get subscription-type subscription))))
            (route-access (get route-access plan))
        )
            (and 
                (is-eq (get status subscription) SUBSCRIPTION_ACTIVE)
                (> (get end-block subscription) stacks-block-height)
                (> (get rides-included subscription) (get rides-used subscription))
                (is-some (index-of route-access route-id))
            )
        )
        false
    )
)

;; Public functions

;; Initialize fare system
(define-public (initialize-fare-system)
    (begin
        (asserts! (is-eq tx-sender (var-get fare-admin)) ERR_UNAUTHORIZED)
        
        ;; Set up default fare rates
        (map-set fare-rates FARE_SINGLE_RIDE {
            fare-type: FARE_SINGLE_RIDE,
            base-amount: (var-get base-fare),
            discount-percentage: u0,
            validity-blocks: u1,
            route-multiplier: u100
        })
        
        (map-set fare-rates FARE_STUDENT_DISCOUNT {
            fare-type: FARE_STUDENT_DISCOUNT,
            base-amount: (var-get base-fare),
            discount-percentage: u50,
            validity-blocks: u1,
            route-multiplier: u100
        })
        
        ;; Set up default route pricing
        (map-set route-pricing ROUTE_BUS {
            route-type: ROUTE_BUS,
            route-name: "City Bus",
            base-multiplier: u100,
            peak-multiplier: u120,
            off-peak-multiplier: u80,
            distance-factor: u100
        })
        
        (map-set route-pricing ROUTE_EXPRESS {
            route-type: ROUTE_EXPRESS,
            route-name: "Express Service",
            base-multiplier: u150,
            peak-multiplier: u180,
            off-peak-multiplier: u120,
            distance-factor: u150
        })
        
        ;; Create default subscription plans
        (map-set subscription-plans u1 {
            plan-name: "Monthly Unlimited",
            duration-blocks: u4320, ;; ~30 days
            price: u50000000, ;; 50 STX
            rides-included: u1000,
            route-access: (list ROUTE_BUS ROUTE_METRO ROUTE_TRAM),
            transferable: false
        })
        
        (ok true)
    )
)

;; Top up user balance
(define-public (top-up-balance (amount uint))
    (let (
        (current-balance (default-to {
            stx-balance: u0,
            ride-credits: u0,
            last-top-up: u0,
            total-spent: u0
        } (map-get? user-balances tx-sender)))
    )
        (try! (stx-transfer? amount tx-sender (as-contract tx-sender)))
        
        (map-set user-balances tx-sender {
            stx-balance: (+ (get stx-balance current-balance) amount),
            ride-credits: (get ride-credits current-balance),
            last-top-up: stacks-block-height,
            total-spent: (get total-spent current-balance)
        })
        
        (print {
            event: "balance-topped-up",
            user: tx-sender,
            amount: amount,
            new-balance: (+ (get stx-balance current-balance) amount)
        })
        
        (ok true)
    )
)

;; Purchase subscription
(define-public (purchase-subscription (plan-id uint))
    (let (
        (plan (unwrap! (map-get? subscription-plans plan-id) ERR_INVALID_SUBSCRIPTION_TYPE))
        (user-balance (unwrap! (map-get? user-balances tx-sender) ERR_INSUFFICIENT_BALANCE))
        (subscription-id (+ (var-get subscription-counter) u1))
        (current-subscription (map-get? user-subscriptions tx-sender))
    )
        (asserts! (is-none current-subscription) ERR_ALREADY_HAS_SUBSCRIPTION)
        (asserts! (>= (get stx-balance user-balance) (get price plan)) ERR_INSUFFICIENT_BALANCE)
        
        ;; Deduct from balance
        (map-set user-balances tx-sender {
            stx-balance: (- (get stx-balance user-balance) (get price plan)),
            ride-credits: (get ride-credits user-balance),
            last-top-up: (get last-top-up user-balance),
            total-spent: (+ (get total-spent user-balance) (get price plan))
        })
        
        ;; Create subscription
        (map-set user-subscriptions tx-sender {
            subscription-id: subscription-id,
            subscription-type: plan-id,
            start-block: stacks-block-height,
            end-block: (+ stacks-block-height (get duration-blocks plan)),
            rides-included: (get rides-included plan),
            rides-used: u0,
            status: SUBSCRIPTION_ACTIVE,
            auto-renew: false
        })
        
        (var-set subscription-counter subscription-id)
        (var-set total-revenue (+ (var-get total-revenue) (get price plan)))
        
        (print {
            event: "subscription-purchased",
            user: tx-sender,
            plan-id: plan-id,
            subscription-id: subscription-id,
            price: (get price plan)
        })
        
        (ok subscription-id)
    )
)

;; Pay fare for a ride
(define-public (pay-fare 
    (route-id uint) 
    (fare-type uint) 
    (origin (string-ascii 50)) 
    (destination (string-ascii 50))
)
    (let (
        (ride-id (+ (var-get ride-counter) u1))
        (is-peak (is-peak-hour stacks-block-height))
        (calculated-fare (calculate-fare route-id fare-type is-peak))
        (user-balance (unwrap! (map-get? user-balances tx-sender) ERR_INSUFFICIENT_BALANCE))
    )
        ;; Check if user has valid subscription first
        (if (has-valid-subscription tx-sender route-id)
            (begin
                ;; Use subscription
                (let (
                    (subscription (unwrap-panic (map-get? user-subscriptions tx-sender)))
                )
                    (map-set user-subscriptions tx-sender 
                        (merge subscription {
                            rides-used: (+ (get rides-used subscription) u1)
                        })
                    )
                    
                    ;; Record ride with zero fare (covered by subscription)
                    (map-set ride-history ride-id {
                        rider: tx-sender,
                        route-id: route-id,
                        fare-paid: u0,
                        payment-method: u2, ;; Subscription payment
                        ride-timestamp: stacks-block-height,
                        origin: origin,
                        destination: destination
                    })
                    
                    (var-set ride-counter ride-id)
                    (var-set total-rides (+ (var-get total-rides) u1))
                    
                    (print {
                        event: "ride-paid-subscription",
                        user: tx-sender,
                        ride-id: ride-id,
                        route-id: route-id
                    })
                    
                    (ok ride-id)
                )
            )
            ;; Pay with balance
            (begin
                (asserts! (>= (get stx-balance user-balance) calculated-fare) ERR_INSUFFICIENT_BALANCE)
                
                ;; Deduct fare from balance
                (map-set user-balances tx-sender {
                    stx-balance: (- (get stx-balance user-balance) calculated-fare),
                    ride-credits: (get ride-credits user-balance),
                    last-top-up: (get last-top-up user-balance),
                    total-spent: (+ (get total-spent user-balance) calculated-fare)
                })
                
                ;; Record ride
                (map-set ride-history ride-id {
                    rider: tx-sender,
                    route-id: route-id,
                    fare-paid: calculated-fare,
                    payment-method: u1, ;; Balance payment
                    ride-timestamp: stacks-block-height,
                    origin: origin,
                    destination: destination
                })
                
                (var-set ride-counter ride-id)
                (var-set total-rides (+ (var-get total-rides) u1))
                (var-set total-revenue (+ (var-get total-revenue) calculated-fare))
                
                (print {
                    event: "ride-paid-balance",
                    user: tx-sender,
                    ride-id: ride-id,
                    route-id: route-id,
                    fare-paid: calculated-fare
                })
                
                (ok ride-id)
            )
        )
    )
)

;; Update fare rates (admin only)
(define-public (update-fare-rate 
    (fare-type uint) 
    (base-amount uint) 
    (discount-percentage uint)
)
    (begin
        (asserts! (is-eq tx-sender (var-get fare-admin)) ERR_UNAUTHORIZED)
        (asserts! (<= discount-percentage u100) ERR_INVALID_FARE_AMOUNT)
        
        (let (
            (current-rate (unwrap! (map-get? fare-rates fare-type) ERR_INVALID_FARE_AMOUNT))
        )
            (map-set fare-rates fare-type 
                (merge current-rate {
                    base-amount: base-amount,
                    discount-percentage: discount-percentage
                })
            )
        )
        
        (print {
            event: "fare-rate-updated",
            fare-type: fare-type,
            base-amount: base-amount,
            discount-percentage: discount-percentage
        })
        
        (ok true)
    )
)

;; Read-only functions

(define-read-only (get-user-balance (user principal))
    (map-get? user-balances user)
)

(define-read-only (get-user-subscription (user principal))
    (map-get? user-subscriptions user)
)

(define-read-only (get-fare-rate (fare-type uint))
    (map-get? fare-rates fare-type)
)

(define-read-only (get-route-pricing (route-id uint))
    (map-get? route-pricing route-id)
)

(define-read-only (get-subscription-plan (plan-id uint))
    (map-get? subscription-plans plan-id)
)

(define-read-only (get-ride-history (ride-id uint))
    (map-get? ride-history ride-id)
)

(define-read-only (calculate-current-fare (route-id uint) (fare-type uint))
    (calculate-fare route-id fare-type (is-peak-hour stacks-block-height))
)

(define-read-only (get-system-stats)
    {
        total-revenue: (var-get total-revenue),
        total-rides: (var-get total-rides),
        total-subscriptions: (var-get subscription-counter),
        base-fare: (var-get base-fare)
    }
)
