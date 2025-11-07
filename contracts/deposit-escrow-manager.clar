;; Rental Property Security Deposit Escrow Manager
;; Manages security deposits with automated dispute resolution and inspection integration

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u100))
(define-constant err-not-found (err u101))
(define-constant err-unauthorized (err u102))
(define-constant err-invalid-amount (err u103))
(define-constant err-already-exists (err u104))
(define-constant err-invalid-status (err u105))
(define-constant err-insufficient-funds (err u106))
(define-constant err-lease-not-ended (err u107))
(define-constant err-already-released (err u108))
(define-constant err-dispute-active (err u109))
(define-constant err-invalid-deduction (err u110))

;; Deposit status types
(define-constant status-active u1)
(define-constant status-inspection-pending u2)
(define-constant status-release-pending u3)
(define-constant status-dispute u4)
(define-constant status-released u5)
(define-constant status-cancelled u6)

;; Data Variables
(define-data-var deposit-counter uint u0)
(define-data-var arbitrator-fee-percentage uint u5) ;; 5% fee for arbitration

;; Data Maps

;; Main deposit records
(define-map deposits
    uint
    {
        landlord: principal,
        tenant: principal,
        property-id: (string-ascii 64),
        amount: uint,
        lease-start: uint,
        lease-end: uint,
        status: uint,
        created-at: uint,
        released-at: (optional uint),
        deduction-amount: uint,
        dispute-raised: bool
    }
)

;; Inspection reports
(define-map inspection-reports
    uint
    {
        inspector: principal,
        deposit-id: uint,
        report-hash: (string-ascii 128),
        damage-assessment: uint,
        photos-hash: (string-ascii 128),
        submitted-at: uint,
        approved: bool
    }
)

;; Damage rules for automated deduction
(define-map damage-rules
    (string-ascii 32)
    {
        max-deduction: uint,
        percentage: uint,
        description: (string-ascii 256)
    }
)

;; Dispute records
(define-map disputes
    uint
    {
        deposit-id: uint,
        raised-by: principal,
        reason: (string-ascii 512),
        arbitrator: (optional principal),
        resolution: (optional (string-ascii 512)),
        resolved: bool,
        resolution-amount: uint,
        created-at: uint,
        resolved-at: (optional uint)
    }
)

;; Arbitrator registry
(define-map arbitrators
    principal
    {
        active: bool,
        cases-resolved: uint,
        rating: uint
    }
)

;; Tenant deposit lookup
(define-map tenant-deposits
    principal
    (list 20 uint)
)

;; Landlord deposit lookup
(define-map landlord-deposits
    principal
    (list 20 uint)
)

;; Read-only functions

(define-read-only (get-deposit (deposit-id uint))
    (map-get? deposits deposit-id)
)

(define-read-only (get-inspection-report (deposit-id uint))
    (map-get? inspection-reports deposit-id)
)

(define-read-only (get-dispute (deposit-id uint))
    (map-get? disputes deposit-id)
)

(define-read-only (get-tenant-deposits (tenant principal))
    (default-to (list) (map-get? tenant-deposits tenant))
)

(define-read-only (get-landlord-deposits (landlord principal))
    (default-to (list) (map-get? landlord-deposits landlord))
)

(define-read-only (get-arbitrator (arbitrator principal))
    (map-get? arbitrators arbitrator)
)

(define-read-only (get-damage-rule (rule-name (string-ascii 32)))
    (map-get? damage-rules rule-name)
)

(define-read-only (calculate-deduction (damage-type (string-ascii 32)) (base-amount uint))
    (let
        (
            (rule (unwrap! (map-get? damage-rules damage-type) (err err-not-found)))
            (calculated (/ (* base-amount (get percentage rule)) u100))
        )
        (ok (if (> calculated (get max-deduction rule))
            (get max-deduction rule)
            calculated
        ))
    )
)

;; Public functions

;; Initialize damage rules
(define-public (initialize-damage-rules)
    (begin
        (asserts! (is-eq tx-sender contract-owner) err-owner-only)
        (map-set damage-rules "minor-wear" {max-deduction: u50000000, percentage: u10, description: "Minor wear and tear"})
        (map-set damage-rules "major-damage" {max-deduction: u500000000, percentage: u50, description: "Major property damage"})
        (map-set damage-rules "cleaning" {max-deduction: u20000000, percentage: u5, description: "Professional cleaning required"})
        (map-set damage-rules "repairs" {max-deduction: u200000000, percentage: u30, description: "Repair work needed"})
        (ok true)
    )
)

;; Create a new deposit escrow
(define-public (create-deposit 
    (landlord principal)
    (tenant principal)
    (property-id (string-ascii 64))
    (amount uint)
    (lease-start uint)
    (lease-end uint)
)
    (let
        (
            (deposit-id (+ (var-get deposit-counter) u1))
        )
        (asserts! (> amount u0) err-invalid-amount)
        (asserts! (< lease-start lease-end) err-invalid-status)
        
        ;; Transfer funds to contract
        (try! (stx-transfer? amount tx-sender (as-contract tx-sender)))
        
        ;; Create deposit record
        (map-set deposits deposit-id {
            landlord: landlord,
            tenant: tenant,
            property-id: property-id,
            amount: amount,
            lease-start: lease-start,
            lease-end: lease-end,
            status: status-active,
            created-at: stacks-block-height,
            released-at: none,
            deduction-amount: u0,
            dispute-raised: false
        })
        
        ;; Update counters and lookups
        (var-set deposit-counter deposit-id)
        (map-set tenant-deposits tenant 
            (unwrap! (as-max-len? (append (get-tenant-deposits tenant) deposit-id) u20) err-invalid-status))
        (map-set landlord-deposits landlord 
            (unwrap! (as-max-len? (append (get-landlord-deposits landlord) deposit-id) u20) err-invalid-status))
        
        (ok deposit-id)
    )
)

;; Submit inspection report
(define-public (submit-inspection-report
    (deposit-id uint)
    (report-hash (string-ascii 128))
    (damage-assessment uint)
    (photos-hash (string-ascii 128))
)
    (let
        (
            (deposit (unwrap! (map-get? deposits deposit-id) err-not-found))
        )
        (asserts! (or (is-eq tx-sender (get landlord deposit)) 
                      (is-eq tx-sender (get tenant deposit))) err-unauthorized)
        (asserts! (is-eq (get status deposit) status-active) err-invalid-status)
        
        (map-set inspection-reports deposit-id {
            inspector: tx-sender,
            deposit-id: deposit-id,
            report-hash: report-hash,
            damage-assessment: damage-assessment,
            photos-hash: photos-hash,
            submitted-at: stacks-block-height,
            approved: false
        })
        
        (map-set deposits deposit-id (merge deposit {status: status-inspection-pending}))
        (ok true)
    )
)

;; Approve inspection and calculate deductions
(define-public (approve-inspection-and-calculate
    (deposit-id uint)
    (deduction-amount uint)
)
    (let
        (
            (deposit (unwrap! (map-get? deposits deposit-id) err-not-found))
            (inspection (unwrap! (map-get? inspection-reports deposit-id) err-not-found))
        )
        (asserts! (is-eq tx-sender (get landlord deposit)) err-unauthorized)
        (asserts! (is-eq (get status deposit) status-inspection-pending) err-invalid-status)
        (asserts! (<= deduction-amount (get amount deposit)) err-invalid-deduction)
        
        (map-set inspection-reports deposit-id (merge inspection {approved: true}))
        (map-set deposits deposit-id (merge deposit {
            status: status-release-pending,
            deduction-amount: deduction-amount
        }))
        
        (ok true)
    )
)

;; Release deposit automatically
(define-public (release-deposit (deposit-id uint))
    (let
        (
            (deposit (unwrap! (map-get? deposits deposit-id) err-not-found))
            (tenant-amount (- (get amount deposit) (get deduction-amount deposit)))
            (landlord-amount (get deduction-amount deposit))
        )
        (asserts! (is-eq (get status deposit) status-release-pending) err-invalid-status)
        (asserts! (>= stacks-block-height (get lease-end deposit)) err-lease-not-ended)
        (asserts! (not (get dispute-raised deposit)) err-dispute-active)
        
        ;; Transfer funds
        (if (> tenant-amount u0)
            (try! (as-contract (stx-transfer? tenant-amount tx-sender (get tenant deposit))))
            true
        )
        
        (if (> landlord-amount u0)
            (try! (as-contract (stx-transfer? landlord-amount tx-sender (get landlord deposit))))
            true
        )
        
        (map-set deposits deposit-id (merge deposit {
            status: status-released,
            released-at: (some stacks-block-height)
        }))
        
        (ok true)
    )
)

;; Raise a dispute
(define-public (raise-dispute
    (deposit-id uint)
    (reason (string-ascii 512))
)
    (let
        (
            (deposit (unwrap! (map-get? deposits deposit-id) err-not-found))
        )
        (asserts! (or (is-eq tx-sender (get tenant deposit)) 
                      (is-eq tx-sender (get landlord deposit))) err-unauthorized)
        (asserts! (is-eq (get status deposit) status-release-pending) err-invalid-status)
        (asserts! (not (get dispute-raised deposit)) err-dispute-active)
        
        (map-set disputes deposit-id {
            deposit-id: deposit-id,
            raised-by: tx-sender,
            reason: reason,
            arbitrator: none,
            resolution: none,
            resolved: false,
            resolution-amount: u0,
            created-at: stacks-block-height,
            resolved-at: none
        })
        
        (map-set deposits deposit-id (merge deposit {
            status: status-dispute,
            dispute-raised: true
        }))
        
        (ok true)
    )
)

;; Register arbitrator
(define-public (register-arbitrator (arbitrator principal))
    (begin
        (asserts! (is-eq tx-sender contract-owner) err-owner-only)
        (map-set arbitrators arbitrator {
            active: true,
            cases-resolved: u0,
            rating: u100
        })
        (ok true)
    )
)

;; Assign arbitrator to dispute
(define-public (assign-arbitrator
    (deposit-id uint)
    (arbitrator principal)
)
    (let
        (
            (dispute (unwrap! (map-get? disputes deposit-id) err-not-found))
            (arb-info (unwrap! (map-get? arbitrators arbitrator) err-not-found))
        )
        (asserts! (is-eq tx-sender contract-owner) err-owner-only)
        (asserts! (get active arb-info) err-invalid-status)
        (asserts! (not (get resolved dispute)) err-invalid-status)
        
        (map-set disputes deposit-id (merge dispute {arbitrator: (some arbitrator)}))
        (ok true)
    )
)

;; Resolve dispute
(define-public (resolve-dispute
    (deposit-id uint)
    (resolution (string-ascii 512))
    (tenant-amount uint)
    (landlord-amount uint)
)
    (let
        (
            (deposit (unwrap! (map-get? deposits deposit-id) err-not-found))
            (dispute (unwrap! (map-get? disputes deposit-id) err-not-found))
            (arbitrator-principal (unwrap! (get arbitrator dispute) err-not-found))
            (arb-info (unwrap! (map-get? arbitrators arbitrator-principal) err-not-found))
            (total-amount (get amount deposit))
            (arbitrator-fee (/ (* total-amount (var-get arbitrator-fee-percentage)) u100))
            (remaining (- total-amount arbitrator-fee))
        )
        (asserts! (is-eq tx-sender arbitrator-principal) err-unauthorized)
        (asserts! (is-eq (get status deposit) status-dispute) err-invalid-status)
        (asserts! (is-eq (+ tenant-amount landlord-amount) remaining) err-invalid-amount)
        
        ;; Transfer funds
        (if (> tenant-amount u0)
            (try! (as-contract (stx-transfer? tenant-amount tx-sender (get tenant deposit))))
            true
        )
        
        (if (> landlord-amount u0)
            (try! (as-contract (stx-transfer? landlord-amount tx-sender (get landlord deposit))))
            true
        )
        
        (try! (as-contract (stx-transfer? arbitrator-fee tx-sender arbitrator-principal)))
        
        ;; Update records
        (map-set disputes deposit-id (merge dispute {
            resolution: (some resolution),
            resolved: true,
            resolution-amount: tenant-amount,
            resolved-at: (some stacks-block-height)
        }))
        
        (map-set deposits deposit-id (merge deposit {
            status: status-released,
            released-at: (some stacks-block-height)
        }))
        
        (map-set arbitrators arbitrator-principal (merge arb-info {
            cases-resolved: (+ (get cases-resolved arb-info) u1)
        }))
        
        (ok true)
    )
)

;; Emergency cancel (only before lease starts)
(define-public (emergency-cancel (deposit-id uint))
    (let
        (
            (deposit (unwrap! (map-get? deposits deposit-id) err-not-found))
        )
        (asserts! (is-eq tx-sender contract-owner) err-owner-only)
        (asserts! (< stacks-block-height (get lease-start deposit)) err-invalid-status)
        (asserts! (is-eq (get status deposit) status-active) err-invalid-status)
        
        ;; Refund full amount to tenant
        (try! (as-contract (stx-transfer? (get amount deposit) tx-sender (get tenant deposit))))
        
        (map-set deposits deposit-id (merge deposit {
            status: status-cancelled,
            released-at: (some stacks-block-height)
        }))
        
        (ok true)
    )
)

;; title: deposit-escrow-manager
;; version:
;; summary:
;; description:

;; traits
;;

;; token definitions
;;

;; constants
;;

;; data vars
;;

;; data maps
;;

;; public functions
;;

;; read only functions
;;

;; private functions
;;

