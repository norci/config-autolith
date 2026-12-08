(in-package #:autolith)

;;;; -- Tool Registry Augmentations --

;;; Extensions that add tools must reach every registry the image creates, not
;;; only the one that exists when the extension loads.
;;; MAKE-DEFAULT-TOOL-REGISTRY has no hook for that, so this file installs one
;;; shared wrapper around it and keeps the augmenters in a list. Reloading an
;;; extension keeps one entry.

(defvar *tool-registry-augmentations* '()
  "Symbols naming functions applied to every registry MAKE-DEFAULT-TOOL-REGISTRY creates.")

(defvar *tool-registry-augmentation-original* nil
  "The MAKE-DEFAULT-TOOL-REGISTRY definition the shared wrapper replaced.")

(defun augmented-make-default-tool-registry (&rest arguments)
  "Create a default tool registry and apply every registered augmentation."
  (let ((registry (apply *tool-registry-augmentation-original* arguments)))
    (dolist (register *tool-registry-augmentations* registry)
      (funcall register registry))))

(defun augment-default-tool-registry (register)
  "Apply REGISTER to every tool registry this image creates.

REGISTER is a symbol naming a function of one registry argument. It is
resolved on every call, so redefining that function takes effect without
registering again. A live application registry also receives it immediately,
so loading an extension into a running image takes effect without a new
application."
  (check-type register symbol)
  (pushnew register *tool-registry-augmentations* :test #'eq)
  (ignore-errors
    (when (and (boundp '*active-application*) *active-application*)
      (funcall register (application-tool-registry *active-application*))))
  register)

(unless (eq (symbol-function 'make-default-tool-registry)
            #'augmented-make-default-tool-registry)
  (setf *tool-registry-augmentation-original*
        (symbol-function 'make-default-tool-registry)
        (symbol-function 'make-default-tool-registry)
        #'augmented-make-default-tool-registry))
