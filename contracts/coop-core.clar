;; Farm-to-Home Cooperative Network - Core Contract
;; Manages contributor shares, purchase orders, delivery confirmations, and payout distribution

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u100))
(define-constant err-not-found (err u101))
(define-constant err-unauthorized (err u102))
(define-constant err-already-exists (err u103))
(define-constant err-insufficient-balance (err u104))
(define-constant err-invalid-amount (err u105))
(define-constant err-invalid-status (err u106))
(define-constant err-delivery-not-confirmed (err u107))
(define-constant err-already-confirmed (err u108))

;; Order status constants
(define-constant status-pending u1)
(define-constant status-paid u2)
(define-constant status-shipped u3)
(define-constant status-delivered u4)
(define-constant status-completed u5)
(define-constant status-cancelled u6)

;; Data Variables
(define-data-var next-order-id uint u1)
(define-data-var next-product-id uint u1)
(define-data-var total-cooperative-shares uint u0)
(define-data-var cooperative-fee-percentage uint u5) ;; 5% fee

;; Data Maps

;; Contributor shares tracking
(define-map contributor-shares
  principal
  {
    shares: uint,
    total-contribution: uint,
    joined-at: uint
  }
)

;; Product listings
(define-map products
  uint
  {
    farmer: principal,
    name: (string-ascii 100),
    price-per-unit: uint,
    available-quantity: uint,
    unit-type: (string-ascii 20),
    active: bool
  }
)

;; Purchase orders
(define-map orders
  uint
  {
    product-id: uint,
    buyer: principal,
    farmer: principal,
    quantity: uint,
    total-amount: uint,
    escrow-amount: uint,
    status: uint,
    delivery-address: (string-ascii 200),
    logistics-partner: (optional principal),
    created-at: uint,
    confirmed-at: (optional uint)
  }
)

;; Logistics partner tracking
(define-map logistics-partners
  principal
  {
    active: bool,
    total-deliveries: uint,
    successful-deliveries: uint,
    shares: uint
  }
)

;; Public Functions

;; Register as a cooperative contributor
(define-public (register-contributor (initial-contribution uint))
  (let
    (
      (contributor tx-sender)
    )
    (asserts! (> initial-contribution u0) err-invalid-amount)
    (asserts! (is-none (map-get? contributor-shares contributor)) err-already-exists)
    
    (map-set contributor-shares
      contributor
      {
        shares: initial-contribution,
        total-contribution: initial-contribution,
        joined-at: stacks-block-height
      }
    )
    (var-set total-cooperative-shares (+ (var-get total-cooperative-shares) initial-contribution))
    (ok true)
  )
)

;; Add shares for existing contributor
(define-public (add-contributor-shares (amount uint))
  (let
    (
      (contributor tx-sender)
      (existing-data (unwrap! (map-get? contributor-shares contributor) err-not-found))
    )
    (asserts! (> amount u0) err-invalid-amount)
    
    (map-set contributor-shares
      contributor
      {
        shares: (+ (get shares existing-data) amount),
        total-contribution: (+ (get total-contribution existing-data) amount),
        joined-at: (get joined-at existing-data)
      }
    )
    (var-set total-cooperative-shares (+ (var-get total-cooperative-shares) amount))
    (ok true)
  )
)

;; List a new product
(define-public (list-product (name (string-ascii 100)) (price-per-unit uint) (quantity uint) (unit-type (string-ascii 20)))
  (let
    (
      (product-id (var-get next-product-id))
      (farmer tx-sender)
    )
    (asserts! (> price-per-unit u0) err-invalid-amount)
    (asserts! (> quantity u0) err-invalid-amount)
    
    (map-set products
      product-id
      {
        farmer: farmer,
        name: name,
        price-per-unit: price-per-unit,
        available-quantity: quantity,
        unit-type: unit-type,
        active: true
      }
    )
    (var-set next-product-id (+ product-id u1))
    (ok product-id)
  )
)

;; Update product availability
(define-public (update-product-quantity (product-id uint) (new-quantity uint))
  (let
    (
      (product (unwrap! (map-get? products product-id) err-not-found))
    )
    (asserts! (is-eq (get farmer product) tx-sender) err-unauthorized)
    
    (map-set products
      product-id
      (merge product { available-quantity: new-quantity })
    )
    (ok true)
  )
)

;; Create purchase order
(define-public (create-order (product-id uint) (quantity uint) (delivery-address (string-ascii 200)))
  (let
    (
      (order-id (var-get next-order-id))
      (product (unwrap! (map-get? products product-id) err-not-found))
      (total-amount (* (get price-per-unit product) quantity))
      (fee-amount (/ (* total-amount (var-get cooperative-fee-percentage)) u100))
      (escrow-amount (+ total-amount fee-amount))
    )
    (asserts! (get active product) err-invalid-status)
    (asserts! (>= (get available-quantity product) quantity) err-insufficient-balance)
    (asserts! (> quantity u0) err-invalid-amount)
    
    ;; Transfer payment to escrow (contract)
    (try! (stx-transfer? escrow-amount tx-sender (as-contract tx-sender)))
    
    ;; Update product quantity
    (map-set products
      product-id
      (merge product { available-quantity: (- (get available-quantity product) quantity) })
    )
    
    ;; Create order
    (map-set orders
      order-id
      {
        product-id: product-id,
        buyer: tx-sender,
        farmer: (get farmer product),
        quantity: quantity,
        total-amount: total-amount,
        escrow-amount: escrow-amount,
        status: status-paid,
        delivery-address: delivery-address,
        logistics-partner: none,
        created-at: stacks-block-height,
        confirmed-at: none
      }
    )
    
    (var-set next-order-id (+ order-id u1))
    (ok order-id)
  )
)

;; Assign logistics partner to order
(define-public (assign-logistics-partner (order-id uint) (partner principal))
  (let
    (
      (order (unwrap! (map-get? orders order-id) err-not-found))
    )
    (asserts! (is-eq (get farmer order) tx-sender) err-unauthorized)
    (asserts! (is-eq (get status order) status-paid) err-invalid-status)
    
    (map-set orders
      order-id
      (merge order { 
        logistics-partner: (some partner),
        status: status-shipped
      })
    )
    (ok true)
  )
)

;; Confirm delivery
(define-public (confirm-delivery (order-id uint))
  (let
    (
      (order (unwrap! (map-get? orders order-id) err-not-found))
    )
    (asserts! (is-eq (get buyer order) tx-sender) err-unauthorized)
    (asserts! (is-eq (get status order) status-shipped) err-invalid-status)
    (asserts! (is-none (get confirmed-at order)) err-already-confirmed)
    
    (map-set orders
      order-id
      (merge order { 
        status: status-delivered,
        confirmed-at: (some stacks-block-height)
      })
    )
    (ok true)
  )
)

;; Process payout after delivery confirmation
(define-public (process-payout (order-id uint))
  (let
    (
      (order (unwrap! (map-get? orders order-id) err-not-found))
      (total-amount (get total-amount order))
      (escrow-amount (get escrow-amount order))
      (fee-amount (- escrow-amount total-amount))
      (logistics-fee (/ total-amount u10)) ;; 10% for logistics
      (farmer-amount (- total-amount logistics-fee))
    )
    (asserts! (is-eq (get status order) status-delivered) err-delivery-not-confirmed)
    
    ;; Pay farmer
    (try! (as-contract (stx-transfer? farmer-amount tx-sender (get farmer order))))
    
    ;; Pay logistics partner if assigned
    (match (get logistics-partner order)
      partner-principal
        (begin
          (try! (as-contract (stx-transfer? logistics-fee tx-sender partner-principal)))
          
          ;; Update logistics partner stats
          (match (map-get? logistics-partners partner-principal)
            existing-partner
              (map-set logistics-partners
                partner-principal
                (merge existing-partner {
                  total-deliveries: (+ (get total-deliveries existing-partner) u1),
                  successful-deliveries: (+ (get successful-deliveries existing-partner) u1)
                })
              )
            ;; First delivery for this partner
            (map-set logistics-partners
              partner-principal
              {
                active: true,
                total-deliveries: u1,
                successful-deliveries: u1,
                shares: u0
              }
            )
          )
        )
      ;; No logistics partner, farmer keeps full amount
      (try! (as-contract (stx-transfer? logistics-fee tx-sender (get farmer order))))
    )
    
    ;; Cooperative fee stays in contract for distribution
    
    ;; Update order status
    (map-set orders
      order-id
      (merge order { status: status-completed })
    )
    
    (ok true)
  )
)

;; Register as logistics partner
(define-public (register-logistics-partner)
  (let
    (
      (partner tx-sender)
    )
    (asserts! (is-none (map-get? logistics-partners partner)) err-already-exists)
    
    (map-set logistics-partners
      partner
      {
        active: true,
        total-deliveries: u0,
        successful-deliveries: u0,
        shares: u0
      }
    )
    (ok true)
  )
)

;; Read-only Functions

(define-read-only (get-contributor-shares (contributor principal))
  (map-get? contributor-shares contributor)
)

(define-read-only (get-product (product-id uint))
  (map-get? products product-id)
)

(define-read-only (get-order (order-id uint))
  (map-get? orders order-id)
)

(define-read-only (get-logistics-partner (partner principal))
  (map-get? logistics-partners partner)
)

(define-read-only (get-total-cooperative-shares)
  (ok (var-get total-cooperative-shares))
)

(define-read-only (get-cooperative-fee-percentage)
  (ok (var-get cooperative-fee-percentage))
)

(define-read-only (get-next-order-id)
  (ok (var-get next-order-id))
)

(define-read-only (get-next-product-id)
  (ok (var-get next-product-id))
)

