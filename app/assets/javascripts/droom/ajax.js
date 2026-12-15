(function () {
  var bind = function (fn, me) {
    return function () {
      return fn.apply(me, arguments);
    };
  };

  jQuery(function ($) {
    var Remote;
    $.fn.remote = function (opts) {
      return this.each(function () {
        return new Remote(this, opts);
      });
    };
    return (Remote = (function () {
      function Remote(element, opts) {
        this.cancel = bind(this.cancel, this);
        this.receive = bind(this.receive, this);
        this.fail = bind(this.fail, this);
        this.progress = bind(this.progress, this);
        this.gotFiles = bind(this.gotFiles, this);
        this.pend = bind(this.pend, this);
        this.activate = bind(this.activate, this);
        this._control = $(element);
        this._options = $.extend({}, opts);
        this._control.attr("data-remote", true);
        this._control.attr("data-type", "html");
        this._fily = false;
        this._control.on("ajax:beforeSend", this.pend);
        this._control.on("ajax:error", this.fail);
        this._control.on("ajax:success", this.receive);
        this._control.on("ajax:filedata", this.gotFiles);
        this._control.on("ajax:progress", this.progress);
        this._control.on("remote:prepare", this._options.on_prepare);
        this._control.on("remote:progress", this._options.on_progress);
        this._control.on("remote:error", this._options.on_error);
        this._control.on("remote:success", this._options.on_success);
        this._control.on("remote:complete", this._options.on_complete);
        this._control.on("remote:cancel", this._options.on_cancel);
        this.activate();
      }

      Remote.prototype.activate = function () {
        this._control.find("a.cancel").click(this.cancel);
        return this._control.trigger("remote:prepare");
      };

      Remote.prototype.pend = function (event, xhr, settings) {
        var base, ref;
        if (this._control.is("form.folder") && this._control.hasClass("waiting")) {
          return false;
        }
        event.stopPropagation();
        event.preventDefault();
        xhr.setRequestHeader("X-PJAX", "true");
        this._control.addClass("waiting");
        this._control.find("input[type=submit]").addClass("waiting");
        return (ref =
          typeof (base = this._options).on_request === "function"
            ? base.on_request(xhr, settings)
            : void 0) != null
          ? ref
          : true;
      };

      Remote.prototype.gotFiles = function (event, elements) {
        this._control.trigger("remote:upload");
        return true;
      };

      Remote.prototype.progress = function (e, prog) {
        return this._control.trigger("remote:progress", prog);
      };

      Remote.prototype.flash = function (message, type) {
        const flashes = document.getElementById("flashes");
        if (!flashes) {
          return;
        }

        // Clear existing flash messages
        flashes.innerHTML = "";

        const flashElement = document.createElement("p");
        flashElement.className = `${type} ready unexpandable`;
        flashElement.style.display = "block";
        flashElement.style.gridRowEnd = "span 2";
        flashElement.innerHTML = `
          <a href="#" class="closer timezone-flash-close" onclick="this.parentElement.remove(); return false;">close</a>
        `;
        flashElement.appendChild(document.createTextNode(message));

        flashes.appendChild(flashElement);

        // Automatically remove flash after 5 seconds
        setTimeout(() => {
          flashElement.remove();
        }, 5000);
      };

      Remote.prototype.showDataroomToast = function (message, type) {
        if (typeof window.CroucherToastMotion?.show === "function") {
          return window.CroucherToastMotion.show(message, type);
        }
        if (typeof $.show_dataroom_toast === "function") {
          return $.show_dataroom_toast(message, type);
        }
        return false;
      };

      Remote.prototype.notify = function (message, type) {
        if (this.showDataroomToast(message, type)) {
          return;
        }
        this.flash(message, type);
      };

      Remote.prototype.fail = function (event, xhr, status) {
        var ref;
        if (this._control.is("form.folder") && xhr.status !== 401) {
          let message = "Folder could not be saved. Please try again.";
          try {
            const errors = JSON.parse(xhr.responseText);
            if (typeof errors === "string") message = errors;
          } catch (error) {
            message = xhr.getResponseHeader("X-Flash-Message") || message;
          }
          this._control.find("p.error").text(message);
          event.stopPropagation();
          this._control.removeClass("waiting").addClass("erratic");
          this._control.find("input[type=submit]").removeClass("waiting");
          this._control.trigger("remote:error", xhr, status);
          return this._control.trigger("remote:complete", status);
        }
        if (xhr.status === 409) {
          if ((ref = $(event.currentTarget).find("p.error")) != null) {
            ref.text(xhr.responseText);
          }
          $('input[type="submit"]').css("background-color", "#9b9b8e");
        }
        if (xhr.status !== 409 && xhr.status !== 401) {
          const creatingUser = this._control.is("form[data-account-creation='true']");
          let validationMessage;
          if (creatingUser && xhr.status === 422) {
            // The remote form requests HTML even when Rails returns JSON.
            try {
              const { errors } = xhr.responseJSON || JSON.parse(xhr.responseText);
              if (Array.isArray(errors)) {
                validationMessage = errors.find(e => typeof e === "string" && e.trim());
              }
            } catch {
              // Never display a raw error page.
            }
          }

          const message = validationMessage || xhr.getResponseHeader("X-Flash-Message") ||
            (creatingUser ? "Could not create the account. Please check the details and try again."
                          : "Something went wrong. Please try again.");
          const type = xhr.getResponseHeader("X-Flash-Type") || "alert";
          this.notify(message, type);

          event.stopPropagation();
          this._control.removeClass("waiting");
          if (creatingUser) {
            this._control.find(":submit").removeClass("waiting");
          } else {
            this._control.trigger("remote:cancel", null);
          }
          return this._control.trigger("remote:complete", status);
        }

        if (xhr.status === 401) {
          window.location.reload();
        }
        event.stopPropagation();
        this._control.removeClass("waiting").addClass("erratic");
        this._control.find("input[type=submit]").removeClass("waiting");
        this._control.trigger("remote:error", xhr, status);
        return this._control.trigger("remote:complete", status);
      };

      Remote.prototype.receive = function (event, data, status, xhr) {
        // Get the explicit headers (no fallbacks here yet)
        const flashMessage = xhr.getResponseHeader("X-Flash-Message");
        const flashType = xhr.getResponseHeader("X-Flash-Type") || "notice";

        console.log("AJAX Response:", flashMessage, flashType);

        responseData = null;
        if (xhr?.responseText && typeof xhr?.responseText === "string") {
          const responseText = xhr.responseText.trim();
          try {
            responseData = JSON.parse(responseText);
          } catch (e) {
            responseData = null;
          }
        }

        const rawMethod = (
          this._control.find("input[name=_method]").val() ||
          this._control.attr("data-method") ||
          this._control.attr("method") ||
          "get"
        ).toLowerCase();

        const writeMethods = ["post", "patch", "put", "delete"];

        // ONLY notify if the server sent a message, OR if it's a write method (using fallback)
        if (flashMessage) {
          this.notify(flashMessage, flashType);
        } else if (writeMethods.includes(rawMethod)) {
          this.notify("Operation completed successfully.", "notice");
        }

        if (responseData?.return === true) {
          const return_url = responseData?.return_url;

          if (return_url) {
            const masks = document.getElementsByClassName("mask");
            const popups = document.getElementsByClassName("popup");

            Array.from(masks).forEach((mask) => {
              mask.style.display = "none";
            });

            Array.from(popups).forEach((popup) => {
              popup.style.display = "none";
            });

            setTimeout(() => {
              window.location.href = return_url;
            }, 2000);
          }
        } else {
          event.stopPropagation();
          this._control.removeClass("waiting");
          this._control.trigger("remote:success", data);
          return this._control.trigger("remote:complete", status);
        }
      };

      Remote.prototype.cancel = function (e) {
        var ref;
        if (e) {
          e.preventDefault();
        }
        this._control.trigger("remote:cancel");
        return (ref = this._form) != null ? ref.remove() : void 0;
      };

      return Remote;
    })());
  });
}).call(this);
