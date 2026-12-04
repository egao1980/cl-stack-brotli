(in-package #:cl-stack-brotli)

;;; Gray binary input streams over Brotli streaming C API.
;;; make-decompressing-stream: compressed source → plain bytes
;;; make-compressing-stream:   plain source → compressed bytes
;;; FIN / FOUT are Lisp octet vectors pinned per Brotli call (#16).

(defclass brotli-stream (trivial-gray-streams:fundamental-binary-input-stream)
  ((source :initarg :source :reader brotli-stream-source)
   (state :initarg :state :accessor %bs-state)
   (fin :initarg :fin :reader %bs-fin)
   (fout :initarg :fout :reader %bs-fout)
   (fin-size :initarg :fin-size :reader %bs-fin-size)
   (fout-size :initarg :fout-size :reader %bs-fout-size)
   (fin-avail :initform 0 :accessor %bs-fin-avail)
   (fin-pos :initform 0 :accessor %bs-fin-pos)
   (fout-avail :initform 0 :accessor %bs-fout-avail)
   (fout-pos :initform 0 :accessor %bs-fout-pos)
   (source-eof :initform nil :accessor %bs-source-eof)
   (finished :initform nil :accessor %bs-finished)
   (closed :initform nil :accessor %bs-closed)))

(defclass brotli-decompressing-stream (brotli-stream) ())
(defclass brotli-compressing-stream (brotli-stream)
  ((op :initform :process :accessor %bcs-op)))

(defun %alloc-stream-buffers (&optional (in-size 4096) (out-size 8192))
  (values (make-array in-size :element-type '(unsigned-byte 8))
          (make-array out-size :element-type '(unsigned-byte 8))
          in-size out-size))

(defun make-decompressing-stream (source)
  "Return a binary input stream that decompresses octets read from SOURCE."
  (check-type source stream)
  (let ((state (%decoder-create (null-pointer) (null-pointer) (null-pointer))))
    (when (null-pointer-p state)
      (error 'brotli-error :message "BrotliDecoderCreateInstance failed"))
    (multiple-value-bind (fin fout fin-size fout-size) (%alloc-stream-buffers)
      (make-instance 'brotli-decompressing-stream
                     :source source :state state
                     :fin fin :fout fout
                     :fin-size fin-size :fout-size fout-size))))

(defun make-compressing-stream (source &key (quality 5) (lgwin 22) (mode :generic))
  "Return a binary input stream that compresses octets read from SOURCE."
  (check-type source stream)
  (check-type quality (integer 0 11))
  (let ((state (%encoder-create (null-pointer) (null-pointer) (null-pointer))))
    (when (null-pointer-p state)
      (error 'brotli-error :message "BrotliEncoderCreateInstance failed"))
    (%encoder-set-parameter state :quality quality)
    (%encoder-set-parameter state :lgwin lgwin)
    (%encoder-set-parameter state :mode
                            (ecase mode
                              (:generic 0) (:text 1) (:font 2)))
    (multiple-value-bind (fin fout fin-size fout-size) (%alloc-stream-buffers)
      (make-instance 'brotli-compressing-stream
                     :source source :state state
                     :fin fin :fout fout
                     :fin-size fin-size :fout-size fout-size))))

(defun %bs-close (stream destroy)
  (unless (%bs-closed stream)
    (setf (%bs-closed stream) t)
    (ignore-errors (funcall destroy (%bs-state stream)))
    (setf (%bs-state stream) (null-pointer)))
  t)

(defmethod close ((stream brotli-decompressing-stream) &key abort)
  (declare (ignore abort))
  (%bs-close stream #'%decoder-destroy))

(defmethod close ((stream brotli-compressing-stream) &key abort)
  (declare (ignore abort))
  (%bs-close stream #'%encoder-destroy))

(defmacro with-pinned-buffers ((stream fin-ptr fout-ptr &rest size-and-pointer-cells) &body body)
  "Run BODY with STREAM's FIN / FOUT Lisp vectors pinned (FIN-PTR, FOUT-PTR) for one
   Brotli call, and the avail-in, next-in, avail-out, next-out, total-out cells."
  (destructuring-bind (avail-in next-in avail-out next-out total-out) size-and-pointer-cells
    `(with-pointer-to-vector-data (,fin-ptr (%bs-fin ,stream))
       (with-pointer-to-vector-data (,fout-ptr (%bs-fout ,stream))
         (with-foreign-objects ((,avail-in :size) (,next-in :pointer) (,avail-out :size)
                                (,next-out :pointer) (,total-out :size))
           ,@body)))))

(defun %bs-serve-byte (stream)
  (when (< (%bs-fout-pos stream) (%bs-fout-avail stream))
    (let ((b (aref (the (simple-array (unsigned-byte 8) (*)) (%bs-fout stream)) (%bs-fout-pos stream))))
      (incf (%bs-fout-pos stream))
      b)))

(defun %bs-refill-input (stream)
  (when (and (zerop (- (%bs-fin-avail stream) (%bs-fin-pos stream)))
             (not (%bs-source-eof stream)))
    ;; What the source has ready, not a full buffer: a flushed block must
    ;; decode before the sender sends the next (http-protocol#47).
    (let ((n (compression-protocol:stream-read-available
              (brotli-stream-source stream) (%bs-fin stream))))
      (when (zerop n)
        (setf (%bs-source-eof stream) t)
        (return-from %bs-refill-input 0))
      (setf (%bs-fin-pos stream) 0
            (%bs-fin-avail stream) n)
      n)))

(defun %bs-input-ready-p (stream)
  "True when input is buffered or the source has some without waiting."
  (or (< (%bs-fin-pos stream) (%bs-fin-avail stream))
      (and (not (%bs-source-eof stream))
           (compression-protocol:octets-ready-p (brotli-stream-source stream)))))

(defun %bds-pump (stream &optional (wait t))
  "Produce more decompressed output into fout. Returns T if progress/EOF settled.
   With WAIT false, decode only input that is there without waiting and
   return NIL when it runs out before any output."
  (when (%bs-finished stream)
    (return-from %bds-pump t))
  (loop
    (when (< (%bs-fout-pos stream) (%bs-fout-avail stream))
      (return t))
    (unless (or wait (%bs-input-ready-p stream))
      (return nil))
    (%bs-refill-input stream)
    (with-pinned-buffers (stream fin-ptr fout-ptr avail-in next-in avail-out next-out total-out)
      (let* ((in-left (- (%bs-fin-avail stream) (%bs-fin-pos stream)))
             (in-ptr (inc-pointer fin-ptr (%bs-fin-pos stream))))
        (setf (mem-ref avail-in :size) in-left
              (mem-ref next-in :pointer) (if (plusp in-left) in-ptr (null-pointer))
              (mem-ref avail-out :size) (%bs-fout-size stream)
              (mem-ref next-out :pointer) fout-ptr
              (mem-ref total-out :size) 0)
        (let ((res (%decoder-decompress-stream
                    (%bs-state stream) avail-in next-in avail-out next-out total-out)))
          (let ((consumed (- in-left (mem-ref avail-in :size)))
                (produced (- (%bs-fout-size stream) (mem-ref avail-out :size))))
            (incf (%bs-fin-pos stream) consumed)
            (setf (%bs-fout-pos stream) 0
                  (%bs-fout-avail stream) produced)
            (ecase res
              (:success
               (setf (%bs-finished stream) t)
               (return t))
              (:needs-more-output
               (when (plusp produced) (return t)))
              (:needs-more-input
               (when (%bs-source-eof stream)
                 (error 'brotli-error :message "truncated Brotli stream"))
               (when (plusp produced) (return t)))
              (:error
               (error 'brotli-error :message "BrotliDecoderDecompressStream failed")))))))))

(defun %bcs-pump (stream)
  (when (%bs-finished stream)
    (return-from %bcs-pump t))
  (loop
    (when (< (%bs-fout-pos stream) (%bs-fout-avail stream))
      (return t))
    (when (and (eq (%bcs-op stream) :process)
               (zerop (- (%bs-fin-avail stream) (%bs-fin-pos stream))))
      (%bs-refill-input stream)
      (when (%bs-source-eof stream)
        (setf (%bcs-op stream) :finish)))
    (with-pinned-buffers (stream fin-ptr fout-ptr avail-in next-in avail-out next-out total-out)
      (let* ((in-left (- (%bs-fin-avail stream) (%bs-fin-pos stream)))
             (in-ptr (inc-pointer fin-ptr (%bs-fin-pos stream)))
             (op (%bcs-op stream)))
        (setf (mem-ref avail-in :size) in-left
              (mem-ref next-in :pointer) (if (plusp in-left) in-ptr (null-pointer))
              (mem-ref avail-out :size) (%bs-fout-size stream)
              (mem-ref next-out :pointer) fout-ptr
              (mem-ref total-out :size) 0)
        (unless (plusp (%encoder-compress-stream
                        (%bs-state stream) op avail-in next-in avail-out next-out total-out))
          (error 'brotli-error :message "BrotliEncoderCompressStream failed"))
        (let ((consumed (- in-left (mem-ref avail-in :size)))
              (produced (- (%bs-fout-size stream) (mem-ref avail-out :size))))
          (incf (%bs-fin-pos stream) consumed)
          (setf (%bs-fout-pos stream) 0
                (%bs-fout-avail stream) produced)
          (when (and (eq op :finish)
                     (zerop (mem-ref avail-in :size))
                     (zerop (%encoder-has-more-output (%bs-state stream)))
                     (plusp (%encoder-is-finished (%bs-state stream))))
            (setf (%bs-finished stream) t))
          (when (or (plusp produced) (%bs-finished stream))
            (return t)))))))

(defmethod trivial-gray-streams:stream-read-byte ((stream brotli-decompressing-stream))
  (or (%bs-serve-byte stream)
      (progn (%bds-pump stream)
             (or (%bs-serve-byte stream) :eof))))

(defmethod trivial-gray-streams:stream-read-byte ((stream brotli-compressing-stream))
  (or (%bs-serve-byte stream)
      (progn (%bcs-pump stream)
             (or (%bs-serve-byte stream) :eof))))

(defun %bs-read-sequence (stream seq start end pump)
  "Fill SEQ[START, END) from FOUT, one REPLACE per block (#16)."
  (let ((i start))
    (loop while (< i end)
          do (when (>= (%bs-fout-pos stream) (%bs-fout-avail stream))
               (funcall pump stream)
               (when (>= (%bs-fout-pos stream) (%bs-fout-avail stream))
                 (return)))
             (let* ((pos (%bs-fout-pos stream))
                    (n (min (- end i) (- (%bs-fout-avail stream) pos))))
               (replace seq (%bs-fout stream) :start1 i :end1 (+ i n) :start2 pos)
               (incf i n)
               (incf (%bs-fout-pos stream) n)))
    i))

(defmethod trivial-gray-streams:stream-read-sequence
    ((stream brotli-decompressing-stream) seq start end &key)
  (%bs-read-sequence stream seq start end #'%bds-pump))

(defmethod trivial-gray-streams:stream-read-sequence
    ((stream brotli-compressing-stream) seq start end &key)
  (%bs-read-sequence stream seq start end #'%bcs-pump))

;;; Streaming: LISTEN and STREAM-READ-AVAILABLE return what the input that is
;;; already there decodes to, so each flushed block reaches the reader before
;;; the sender sends the next (http-protocol#47).

(defun %bs-output-ready-p (stream)
  (< (%bs-fout-pos stream) (%bs-fout-avail stream)))

(defmethod trivial-gray-streams:stream-listen ((stream brotli-decompressing-stream))
  (and (not (%bs-closed stream))
       (or (%bs-output-ready-p stream)
           (and (%bds-pump stream nil)
                (%bs-output-ready-p stream)))))

(defmethod compression-protocol:stream-read-available
    ((stream brotli-decompressing-stream) buffer)
  (let ((end (length buffer))
        (i 0))
    (when (plusp end)
      ;; Wait for the first block only.
      (unless (%bs-output-ready-p stream)
        (%bds-pump stream))
      (loop while (< i end)
            do (unless (%bs-output-ready-p stream)
                 (unless (and (%bds-pump stream nil) (%bs-output-ready-p stream))
                   (return)))
               (let* ((pos (%bs-fout-pos stream))
                      (n (min (- end i) (- (%bs-fout-avail stream) pos))))
                 (replace buffer (%bs-fout stream) :start1 i :end1 (+ i n) :start2 pos)
                 (incf i n)
                 (incf (%bs-fout-pos stream) n))))
    i))
