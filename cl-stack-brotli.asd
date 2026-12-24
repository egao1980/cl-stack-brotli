(defsystem "cl-stack-brotli"
  :version "1.2.1.6"
  :description "Brotli native overlays + thin CFFI for cl-stack Content-Encoding"
  :author "Nikolai Matiushev"
  :license "MIT"
  :defsystem-depends-on ("asdf-native")
  :depends-on ("cffi" (:version "buffer-protocol" "0.1.0") "trivial-gray-streams" (:version "compression-protocol" "0.11.1"))
  :serial t
  :pathname "src"
  :components ((:file "package")
               ;; $CL_STACK_BROTLI_NATIVE, native/ (overlay), lib/<os>-<arch>/ (checkout), else the system library; missing → warning (it loaded lazily before).
               ;; Dependency first: dec and enc link against common.
               (:native-library "brotlicommon" :versions ("1") :env "CL_STACK_BROTLI_NATIVE" :system t :optional t)
               (:native-library "brotlidec" :versions ("1") :env "CL_STACK_BROTLI_NATIVE" :system t :optional t)
               (:native-library "brotlienc" :versions ("1") :env "CL_STACK_BROTLI_NATIVE" :system t :optional t)
               (:file "ffi")
               (:file "api")
               (:file "streams")
               (:file "compression"))
  :in-order-to ((test-op (test-op "cl-stack-brotli/tests")))
  ;; Overlays: lib/<os>-<arch>/ per platform, from the :native-library components.
  :properties (:cl-repo (:provides ("cl-stack-brotli"))))

(defsystem "cl-stack-brotli/tests"
  :depends-on ("cl-stack-brotli" "compression-protocol/testing" (:version "rove" "0.15.1") (:version "rove-fixtures" "0.1.2"))
  :pathname "tests"
  :serial t
  :components ((:file "package")
               (:file "api-test")
               (:file "streams-test")
               (:file "streaming-test")
               (:file "protocol-test"))
  :perform (test-op (o c)
             (unless (symbol-call :rove :run c)
               (error "tests failed for ~A" (component-name c)))))
