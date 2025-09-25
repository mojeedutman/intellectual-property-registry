;; IP Registry Smart Contract
;; Register intellectual property with tamper-proof timestamps and ownership records
;; This contract enables secure registration of patents, trademarks, copyrights, and trade secrets

;; Constants
(define-constant CONTRACT-OWNER tx-sender)
(define-constant ERR-NOT-AUTHORIZED (err u100))
(define-constant ERR-INVALID-IP-TYPE (err u101))
(define-constant ERR-REGISTRATION-NOT-FOUND (err u102))
(define-constant ERR-ALREADY-REGISTERED (err u103))
(define-constant ERR-INVALID-HASH (err u104))
(define-constant ERR-INSUFFICIENT-FEE (err u105))
(define-constant ERR-TRANSFER-FAILED (err u106))
(define-constant ERR-INVALID-OWNER (err u107))
(define-constant ERR-PENDING-TRANSFER (err u108))

;; IP Types
(define-constant IP-TYPE-PATENT u1)
(define-constant IP-TYPE-TRADEMARK u2) 
(define-constant IP-TYPE-COPYRIGHT u3)
(define-constant IP-TYPE-TRADE-SECRET u4)

;; Registration Status
(define-constant STATUS-ACTIVE u1)
(define-constant STATUS-PENDING u2)
(define-constant STATUS-DISPUTED u3)
(define-constant STATUS-EXPIRED u4)

;; Registration Fees (in microSTX)
(define-constant PATENT-FEE u5000000) ;; 5 STX
(define-constant TRADEMARK-FEE u3000000) ;; 3 STX  
(define-constant COPYRIGHT-FEE u1000000) ;; 1 STX
(define-constant TRADE-SECRET-FEE u2000000) ;; 2 STX

;; Data Variables
(define-data-var registration-counter uint u0)
(define-data-var transfer-counter uint u0)
(define-data-var total-fees-collected uint u0)
(define-data-var contract-paused bool false)

;; Data Maps

;; IP Registrations
(define-map ip-registrations
    uint ;; registration-id
    {
        owner: principal,
        ip-type: uint, ;; 1=patent, 2=trademark, 3=copyright, 4=trade-secret
        title: (string-ascii 128),
        description: (string-ascii 512),
        document-hash: (buff 32), ;; SHA-256 hash of the IP document
        registration-date: uint, ;; block height
        expiry-date: (optional uint), ;; block height (optional for some IP types)
        status: uint, ;; 1=active, 2=pending, 3=disputed, 4=expired
        priority-date: (optional uint), ;; for patent priority claims
        jurisdiction: (string-ascii 32), ;; legal jurisdiction
        tags: (string-ascii 256) ;; searchable tags
    }
)

;; Hash to Registration ID mapping (prevents duplicate registrations)
(define-map hash-to-registration (buff 32) uint)

;; Owner to Registration IDs mapping
(define-map owner-registrations
    principal
    (list 100 uint) ;; list of registration IDs owned by this principal
)

;; Transfer requests
(define-map transfer-requests
    uint ;; transfer-id
    {
        registration-id: uint,
        from-owner: principal,
        to-owner: principal,
        transfer-fee: uint,
        request-date: uint,
        status: uint ;; 1=pending, 2=completed, 3=rejected
    }
)

;; License agreements
(define-map licenses
    {registration-id: uint, licensee: principal}
    {
        licensor: principal,
        license-fee: uint,
        start-date: uint,
        end-date: (optional uint),
        exclusive: bool,
        terms: (string-ascii 256)
    }
)

;; Prior art references
(define-map prior-art
    uint ;; registration-id
    (list 10 (buff 32)) ;; list of document hashes for prior art
)

;; Search index by IP type
(define-map registrations-by-type
    uint ;; ip-type
    (list 1000 uint) ;; list of registration IDs
)

;; User profiles
(define-map user-profiles
    principal
    {
        total-registrations: uint,
        verified: bool,
        registration-date: uint,
        reputation-score: uint
    }
)

;; Public Functions

;; Register new intellectual property
(define-public (register-ip 
    (ip-type uint)
    (title (string-ascii 128))
    (description (string-ascii 512)) 
    (document-hash (buff 32))
    (jurisdiction (string-ascii 32))
    (tags (string-ascii 256))
    (priority-date (optional uint))
    (expiry-blocks (optional uint))
    )
    (let
        (
            (registration-id (+ (var-get registration-counter) u1))
            (registration-fee (get-registration-fee ip-type))
            (expiry-date (match expiry-blocks exp-blocks (some (+ stacks-block-height exp-blocks)) none))
        )
        ;; Validate inputs
        (asserts! (not (var-get contract-paused)) ERR-NOT-AUTHORIZED)
        (asserts! (and (>= ip-type u1) (<= ip-type u4)) ERR-INVALID-IP-TYPE)
        (asserts! (> (len document-hash) u0) ERR-INVALID-HASH)
        (asserts! (is-none (map-get? hash-to-registration document-hash)) ERR-ALREADY-REGISTERED)
        
        ;; Collect registration fee
        (try! (stx-transfer? registration-fee tx-sender (as-contract tx-sender)))
        
        ;; Create registration record
        (map-set ip-registrations registration-id {
            owner: tx-sender,
            ip-type: ip-type,
            title: title,
            description: description,
            document-hash: document-hash,
            registration-date: stacks-block-height,
            expiry-date: expiry-date,
            status: STATUS-ACTIVE,
            priority-date: priority-date,
            jurisdiction: jurisdiction,
            tags: tags
        })
        
        ;; Map hash to registration ID
        (map-set hash-to-registration document-hash registration-id)
        
        ;; Update owner registrations
        (let
            (
                (existing-regs (default-to (list) (map-get? owner-registrations tx-sender)))
            )
            (map-set owner-registrations tx-sender (unwrap! (as-max-len? (append existing-regs registration-id) u100) ERR-NOT-AUTHORIZED))
        )
        
        ;; Update registrations by type
        (let
            (
                (type-regs (default-to (list) (map-get? registrations-by-type ip-type)))
            )
            (map-set registrations-by-type ip-type (unwrap! (as-max-len? (append type-regs registration-id) u1000) ERR-NOT-AUTHORIZED))
        )
        
        ;; Update user profile
        (let
            (
                (profile (default-to {
                    total-registrations: u0,
                    verified: false,
                    registration-date: stacks-block-height,
                    reputation-score: u50
                } (map-get? user-profiles tx-sender)))
            )
            (map-set user-profiles tx-sender 
                (merge profile {
                    total-registrations: (+ (get total-registrations profile) u1)
                })
            )
        )
        
        ;; Update counters
        (var-set registration-counter registration-id)
        (var-set total-fees-collected (+ (var-get total-fees-collected) registration-fee))
        
        (ok registration-id)
    )
)

;; Transfer ownership of IP registration
(define-public (transfer-ownership (registration-id uint) (new-owner principal) (transfer-fee uint))
    (let
        (
            (registration (unwrap! (map-get? ip-registrations registration-id) ERR-REGISTRATION-NOT-FOUND))
            (transfer-id (+ (var-get transfer-counter) u1))
        )
        ;; Validate ownership and status
        (asserts! (is-eq tx-sender (get owner registration)) ERR-NOT-AUTHORIZED)
        (asserts! (is-eq (get status registration) STATUS-ACTIVE) ERR-NOT-AUTHORIZED)
        
        ;; Collect transfer fee if specified
        (if (> transfer-fee u0)
            (try! (stx-transfer? transfer-fee new-owner tx-sender))
            true
        )
        
        ;; Update registration ownership
        (map-set ip-registrations registration-id
            (merge registration {owner: new-owner})
        )
        
        ;; Note: For simplicity, we don't remove from old owner list in this implementation
        ;; In production, implement proper list management
        
        ;; Add to new owner registrations
        (let
            (
                (new-regs (default-to (list) (map-get? owner-registrations new-owner)))
            )
            (map-set owner-registrations new-owner (unwrap! (as-max-len? (append new-regs registration-id) u100) ERR-NOT-AUTHORIZED))
        )
        
        ;; Record transfer
        (map-set transfer-requests transfer-id {
            registration-id: registration-id,
            from-owner: tx-sender,
            to-owner: new-owner,
            transfer-fee: transfer-fee,
            request-date: stacks-block-height,
            status: u2 ;; completed
        })
        
        (var-set transfer-counter transfer-id)
        
        (ok transfer-id)
    )
)

;; Create license agreement
(define-public (create-license 
    (registration-id uint)
    (licensee principal)
    (license-fee uint)
    (duration-blocks (optional uint))
    (exclusive bool)
    (terms (string-ascii 256))
    )
    (let
        (
            (registration (unwrap! (map-get? ip-registrations registration-id) ERR-REGISTRATION-NOT-FOUND))
            (end-date (match duration-blocks dur (some (+ stacks-block-height dur)) none))
        )
        ;; Validate ownership
        (asserts! (is-eq tx-sender (get owner registration)) ERR-NOT-AUTHORIZED)
        (asserts! (is-eq (get status registration) STATUS-ACTIVE) ERR-NOT-AUTHORIZED)
        
        ;; Collect license fee
        (if (> license-fee u0)
            (try! (stx-transfer? license-fee licensee tx-sender))
            true
        )
        
        ;; Create license
        (map-set licenses {registration-id: registration-id, licensee: licensee} {
            licensor: tx-sender,
            license-fee: license-fee,
            start-date: stacks-block-height,
            end-date: end-date,
            exclusive: exclusive,
            terms: terms
        })
        
        (ok true)
    )
)

;; Add prior art reference
(define-public (add-prior-art (registration-id uint) (art-hash (buff 32)))
    (let
        (
            (registration (unwrap! (map-get? ip-registrations registration-id) ERR-REGISTRATION-NOT-FOUND))
            (existing-art (default-to (list) (map-get? prior-art registration-id)))
        )
        ;; Only patent owner or contract owner can add prior art
        (asserts! (or (is-eq tx-sender (get owner registration)) (is-eq tx-sender CONTRACT-OWNER)) ERR-NOT-AUTHORIZED)
        
        ;; Add to prior art list
        (map-set prior-art registration-id (unwrap! (as-max-len? (append existing-art art-hash) u10) ERR-NOT-AUTHORIZED))
        
        (ok true)
    )
)

;; Update registration status (admin only)
(define-public (update-status (registration-id uint) (new-status uint))
    (let
        (
            (registration (unwrap! (map-get? ip-registrations registration-id) ERR-REGISTRATION-NOT-FOUND))
        )
        (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-NOT-AUTHORIZED)
        (asserts! (and (>= new-status u1) (<= new-status u4)) ERR-INVALID-IP-TYPE)
        
        ;; Update status
        (map-set ip-registrations registration-id
            (merge registration {status: new-status})
        )
        
        (ok true)
    )
)

;; Verify user (admin only)
(define-public (verify-user (user principal))
    (let
        (
            (profile (default-to {
                total-registrations: u0,
                verified: false,
                registration-date: stacks-block-height,
                reputation-score: u50
            } (map-get? user-profiles user)))
        )
        (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-NOT-AUTHORIZED)
        
        (map-set user-profiles user
            (merge profile {verified: true, reputation-score: u100})
        )
        
        (ok true)
    )
)

;; Withdraw fees (admin only)
(define-public (withdraw-fees (amount uint))
    (begin
        (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-NOT-AUTHORIZED)
        (asserts! (<= amount (var-get total-fees-collected)) ERR-INSUFFICIENT-FEE)
        
        (try! (as-contract (stx-transfer? amount tx-sender CONTRACT-OWNER)))
        (var-set total-fees-collected (- (var-get total-fees-collected) amount))
        
        (ok true)
    )
)

;; Pause/unpause contract (admin only)
(define-public (set-contract-paused (paused bool))
    (begin
        (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-NOT-AUTHORIZED)
        (var-set contract-paused paused)
        (ok true)
    )
)

;; Read-Only Functions

;; Get registration details
(define-read-only (get-registration (registration-id uint))
    (map-get? ip-registrations registration-id)
)

;; Get registration by document hash
(define-read-only (get-registration-by-hash (document-hash (buff 32)))
    (match (map-get? hash-to-registration document-hash)
        reg-id (map-get? ip-registrations reg-id)
        none
    )
)

;; Get registrations by owner
(define-read-only (get-owner-registrations (owner principal))
    (map-get? owner-registrations owner)
)

;; Get registrations by type
(define-read-only (get-registrations-by-type (ip-type uint))
    (map-get? registrations-by-type ip-type)
)

;; Get user profile
(define-read-only (get-user-profile (user principal))
    (map-get? user-profiles user)
)

;; Get license details
(define-read-only (get-license (registration-id uint) (licensee principal))
    (map-get? licenses {registration-id: registration-id, licensee: licensee})
)

;; Get prior art
(define-read-only (get-prior-art (registration-id uint))
    (map-get? prior-art registration-id)
)

;; Get transfer details
(define-read-only (get-transfer (transfer-id uint))
    (map-get? transfer-requests transfer-id)
)

;; Verify document authenticity
(define-read-only (verify-document (document-hash (buff 32)))
    (is-some (map-get? hash-to-registration document-hash))
)

;; Get registration fee for IP type
(define-read-only (get-registration-fee (ip-type uint))
    (if (is-eq ip-type IP-TYPE-PATENT) PATENT-FEE
    (if (is-eq ip-type IP-TYPE-TRADEMARK) TRADEMARK-FEE
    (if (is-eq ip-type IP-TYPE-COPYRIGHT) COPYRIGHT-FEE
    (if (is-eq ip-type IP-TYPE-TRADE-SECRET) TRADE-SECRET-FEE
    u0
    ))))
)

;; Get contract statistics
(define-read-only (get-contract-stats)
    {
        total-registrations: (var-get registration-counter),
        total-transfers: (var-get transfer-counter),
        total-fees-collected: (var-get total-fees-collected),
        contract-paused: (var-get contract-paused)
    }
)

;; Check if registration is expired
(define-read-only (is-registration-expired (registration-id uint))
    (match (map-get? ip-registrations registration-id)
        registration (match (get expiry-date registration)
            exp-date (>= stacks-block-height exp-date)
            false
        )
        false
    )
)

;; Get IP type name
(define-read-only (get-ip-type-name (ip-type uint))
    (if (is-eq ip-type IP-TYPE-PATENT) "Patent"
    (if (is-eq ip-type IP-TYPE-TRADEMARK) "Trademark"
    (if (is-eq ip-type IP-TYPE-COPYRIGHT) "Copyright"
    (if (is-eq ip-type IP-TYPE-TRADE-SECRET) "Trade Secret"
    "Unknown"
    ))))
)

