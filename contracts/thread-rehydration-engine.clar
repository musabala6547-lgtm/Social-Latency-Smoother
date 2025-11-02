;; Thread Rehydration Engine
;; Restores lost context for week-late replies

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u100))
(define-constant err-not-found (err u101))
(define-constant err-already-exists (err u102))
(define-constant err-invalid-input (err u103))
(define-constant err-unauthorized (err u104))
(define-constant err-thread-inactive (err u105))

;; Data Variables
(define-data-var thread-id-nonce uint u0)
(define-data-var context-snapshot-nonce uint u0)
(define-data-var max-thread-age uint u604800) ;; 7 days in seconds

;; Data Maps
(define-map threads
  { thread-id: uint }
  {
    creator: principal,
    subject: (string-ascii 256),
    created-at: uint,
    last-activity: uint,
    participant-count: uint,
    context-hash: (buff 32),
    is-active: bool
  }
)

(define-map thread-participants
  { thread-id: uint, participant: principal }
  {
    joined-at: uint,
    last-interaction: uint,
    interaction-count: uint,
    engagement-score: uint
  }
)

(define-map context-snapshots
  { snapshot-id: uint }
  {
    thread-id: uint,
    timestamp: uint,
    context-summary: (string-utf8 512),
    snapshot-by: principal,
    relevance-score: uint
  }
)

(define-map participant-engagement-history
  { participant: principal }
  {
    total-threads: uint,
    total-interactions: uint,
    average-response-time: uint,
    last-active: uint
  }
)

;; Private Functions
(define-private (is-contract-owner)
  (is-eq tx-sender contract-owner)
)

(define-private (calculate-engagement-score (interaction-count uint) (time-gap uint))
  (let
    (
      (base-score (* interaction-count u10))
      (time-penalty (/ time-gap u3600)) ;; Penalty per hour
    )
    (if (> base-score time-penalty)
      (- base-score time-penalty)
      u0
    )
  )
)

(define-private (is-thread-active (thread-id uint))
  (match (map-get? threads { thread-id: thread-id })
    thread-data (get is-active thread-data)
    false
  )
)

;; Public Functions

;; Create a new conversation thread
(define-public (create-thread (subject (string-ascii 256)) (context-hash (buff 32)))
  (let
    (
      (new-thread-id (+ (var-get thread-id-nonce) u1))
      (current-block-height stacks-block-height)
    )
    (asserts! (> (len subject) u0) err-invalid-input)
    (map-set threads
      { thread-id: new-thread-id }
      {
        creator: tx-sender,
        subject: subject,
        created-at: current-block-height,
        last-activity: current-block-height,
        participant-count: u1,
        context-hash: context-hash,
        is-active: true
      }
    )
    (map-set thread-participants
      { thread-id: new-thread-id, participant: tx-sender }
      {
        joined-at: current-block-height,
        last-interaction: current-block-height,
        interaction-count: u1,
        engagement-score: u10
      }
    )
    (var-set thread-id-nonce new-thread-id)
    (ok new-thread-id)
  )
)

;; Join an existing thread
(define-public (join-thread (thread-id uint))
  (let
    (
      (thread (unwrap! (map-get? threads { thread-id: thread-id }) err-not-found))
      (current-block-height stacks-block-height)
    )
    (asserts! (get is-active thread) err-thread-inactive)
    (asserts! (is-none (map-get? thread-participants { thread-id: thread-id, participant: tx-sender })) err-already-exists)
    (map-set threads
      { thread-id: thread-id }
      (merge thread { 
        participant-count: (+ (get participant-count thread) u1),
        last-activity: current-block-height
      })
    )
    (map-set thread-participants
      { thread-id: thread-id, participant: tx-sender }
      {
        joined-at: current-block-height,
        last-interaction: current-block-height,
        interaction-count: u0,
        engagement-score: u0
      }
    )
    (ok true)
  )
)

;; Record an interaction in a thread
(define-public (record-interaction (thread-id uint))
  (let
    (
      (thread (unwrap! (map-get? threads { thread-id: thread-id }) err-not-found))
      (participant-data (unwrap! (map-get? thread-participants { thread-id: thread-id, participant: tx-sender }) err-unauthorized))
      (current-block-height stacks-block-height)
      (time-gap (- current-block-height (get last-interaction participant-data)))
      (new-interaction-count (+ (get interaction-count participant-data) u1))
      (new-engagement-score (calculate-engagement-score new-interaction-count time-gap))
    )
    (asserts! (get is-active thread) err-thread-inactive)
    (map-set threads
      { thread-id: thread-id }
      (merge thread { last-activity: current-block-height })
    )
    (map-set thread-participants
      { thread-id: thread-id, participant: tx-sender }
      (merge participant-data {
        last-interaction: current-block-height,
        interaction-count: new-interaction-count,
        engagement-score: new-engagement-score
      })
    )
    (ok new-engagement-score)
  )
)

;; Create a context snapshot for late replies
(define-public (create-context-snapshot (thread-id uint) (context-summary (string-utf8 512)) (relevance-score uint))
  (let
    (
      (thread (unwrap! (map-get? threads { thread-id: thread-id }) err-not-found))
      (participant-data (unwrap! (map-get? thread-participants { thread-id: thread-id, participant: tx-sender }) err-unauthorized))
      (new-snapshot-id (+ (var-get context-snapshot-nonce) u1))
      (current-block-height stacks-block-height)
    )
    (asserts! (get is-active thread) err-thread-inactive)
    (asserts! (> (len context-summary) u0) err-invalid-input)
    (map-set context-snapshots
      { snapshot-id: new-snapshot-id }
      {
        thread-id: thread-id,
        timestamp: current-block-height,
        context-summary: context-summary,
        snapshot-by: tx-sender,
        relevance-score: relevance-score
      }
    )
    (var-set context-snapshot-nonce new-snapshot-id)
    (ok new-snapshot-id)
  )
)

;; Update participant engagement history
(define-public (update-engagement-history (avg-response-time uint))
  (let
    (
      (current-history (default-to
        { total-threads: u0, total-interactions: u0, average-response-time: u0, last-active: u0 }
        (map-get? participant-engagement-history { participant: tx-sender })
      ))
      (current-block-height stacks-block-height)
    )
    (map-set participant-engagement-history
      { participant: tx-sender }
      {
        total-threads: (+ (get total-threads current-history) u1),
        total-interactions: (+ (get total-interactions current-history) u1),
        average-response-time: avg-response-time,
        last-active: current-block-height
      }
    )
    (ok true)
  )
)

;; Deactivate a thread
(define-public (deactivate-thread (thread-id uint))
  (let
    (
      (thread (unwrap! (map-get? threads { thread-id: thread-id }) err-not-found))
    )
    (asserts! (is-eq tx-sender (get creator thread)) err-unauthorized)
    (map-set threads
      { thread-id: thread-id }
      (merge thread { is-active: false })
    )
    (ok true)
  )
)

;; Read-only Functions

(define-read-only (get-thread (thread-id uint))
  (ok (unwrap! (map-get? threads { thread-id: thread-id }) err-not-found))
)

(define-read-only (get-participant-info (thread-id uint) (participant principal))
  (ok (unwrap! (map-get? thread-participants { thread-id: thread-id, participant: participant }) err-not-found))
)

(define-read-only (get-context-snapshot (snapshot-id uint))
  (ok (unwrap! (map-get? context-snapshots { snapshot-id: snapshot-id }) err-not-found))
)

(define-read-only (get-engagement-history (participant principal))
  (ok (unwrap! (map-get? participant-engagement-history { participant: participant }) err-not-found))
)

(define-read-only (get-thread-id-nonce)
  (ok (var-get thread-id-nonce))
)

(define-read-only (get-context-snapshot-nonce)
  (ok (var-get context-snapshot-nonce))
)

;; title: thread-rehydration-engine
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

