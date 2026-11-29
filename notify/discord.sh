#!/usr/bin/env sh

# Discord notify module for dciu.sh

# Required:
#DISCORD_WEBHOOK_URL=""
# Optional:
#DISCORD_USERNAME=""
#DISCORD_AVATAR_URL=""

discord_send() {
  # Arguments: event, container name, image, old digest, new digest, mode, running state, message
  event="$1"
  container="$2"
  image="$3"
  old_digest="$4"
  new_digest="$5"
  mode="$6"
  running="$7"
  message="$8"

  # Ensure webhook URL is set
  if [ -z "$DISCORD_WEBHOOK_URL" ]; then
    _err "You didn't specify a Discord webhook url DISCORD_WEBHOOK_URL yet."
    return 1
  fi

  # Compute accent color based on event type
  case "$event" in
    update_available) color=16776960 ;; # yellow
    updated) color=65280 ;;             # green
    update_failed) color=16711680 ;;    # red
    update_skipped) color=8421504 ;;    # grey
    check_failed) color=16753920 ;;     # orange
    *) color=0 ;;                       # default
  esac

  # ISO8601 UTC timestamp
  timestamp=$(date -u +"%Y-%m-%dT%H:%M:%SZ")

  # Escape dynamic values
  evt=$(_escape_json "$event")
  cn=$(_escape_json "$container")
  img=$(_escape_json "$image")
  od=$(_escape_json "${old_digest:-unknown}")
  nd=$(_escape_json "${new_digest:-unknown}")
  rn=$(_escape_json "$running")
  md=$(_escape_json "$mode")
  msg=$(_escape_json "$message")
  ts=$(_escape_json "$timestamp")
  src=$(_escape_json "$NOTIFY_SOURCE")

  # Build optional fields
  username_field=""
  avatar_field=""
  if [ -n "$DISCORD_USERNAME" ]; then
    username_field=",\"username\":\"$(_escape_json "$DISCORD_USERNAME")\""
    _debug2 "username_field" "$username_field"
  fi
  if [ -n "$DISCORD_AVATAR_URL" ]; then
    avatar_field=",\"avatar_url\":\"$(_escape_json "$DISCORD_AVATAR_URL")\""
    _debug2 "avatar_field" "$avatar_field"
  fi

  button_url=$(_escape_json "$IMAGE_REGISTRY_URL")

  _debug "button_url" "$button_url"

  # a link button to the image's page, named after the site it opens (the link's host and port, without a login and
  # a leading www.); none when there is no page to link to
  button_row=""
  if [ -n "$button_url" ]; then
    button_site="${IMAGE_REGISTRY_URL#*://}"
    button_site="${button_site%%/*}"
    button_site="${button_site%%[?#]*}"
    button_site="${button_site##*@}"
    button_site="${button_site#[Ww][Ww][Ww].}"
    if [ "$button_site" = "hub.docker.com" ]; then
      button_label="View on Docker Hub 🐳"
    else
      button_label="View on $button_site"
    fi
    # Discord refuses the whole message for a button label over 80 characters (the Image line names the image anyway)
    if [ "${#button_label}" -gt 80 ]; then
      button_label="View image"
    fi
    button_label=$(_escape_json "$button_label")
    button_row=$(
      cat << EOF
        {
          "type": 1,
          "components": [
            {
              "type": 2,
              "style": 5,
              "label": "$button_label",
              "url": "$button_url"
            }
          ]
        },
EOF
    )
  fi

  # Send to Discord webhook with components V2 enabled (the URL may have a query already, e.g. ?thread_id=...)
  case "$DISCORD_WEBHOOK_URL" in
    *\?*) sep='&' ;;
    *) sep='?' ;;
  esac
  webhook_url="$DISCORD_WEBHOOK_URL${sep}wait=true&with_components=true"
  _secure_debug "webhook_url" "$webhook_url"

  _discord_post "$button_row" || return 1
  # Discord refuses the whole message for a button link it doesn't accept (e.g. a host without a dot; its answer only
  # names the components): once more without the button, and that answer decides
  if [ "$status_code" = 400 ] && [ -n "$button_row" ]; then
    case "$response" in
      *components*)
        _info "Discord refused the message with the button (link $IMAGE_REGISTRY_URL), sending the notification without the button"
        _discord_post "" || return 1
        ;;
    esac
  fi

  case "$status_code" in
    2[0-9][0-9]) return 0 ;;
  esac
  _err "Failed to send Discord notification, HTTP status: $status_code"
  [ -z "$response" ] || _err "$response"
  return 1
}

# button_row: send the message (with that button row before the footer, or none) to webhook_url; sets status_code and
# response (the webhook token hidden). 1 when the request could not be sent
_discord_post() {
  # Build payload with Container and Components V2
  payload=$(
    cat << EOF
{
  "flags": 32768${username_field}${avatar_field},
  "components": [
    {
      "type": 17,
      "accent_color": $color,
      "components": [
        {
          "type": 10,
          "content": "# dciu.sh: $evt"
        },
        {
          "type": 10,
          "content": "## :package: Container: $cn"
        },
        {
          "type": 10,
          "content": "### :cd: Image: $img"
        },
        {
          "type": 14,
          "divider": false,
          "spacing": 1
        },
        {
          "type": 10,
          "content": "Old Digest: \`$od\`"
        },
        {
          "type": 10,
          "content": ":arrow_down:"
        },
        {
          "type": 10,
          "content": "New Digest: \`$nd\`"
        },
        {
          "type": 14,
          "divider": false,
          "spacing": 1
        },
        {
          "type": 10,
          "content": ":man_running_facing_right: Running: $rn"
        },
        {
          "type": 10,
          "content": ":gear: Mode: $md"
        },
        {
          "type": 14,
          "divider": true,
          "spacing": 2
        },
        {
          "type": 10,
          "content": "### :clipboard: Message:\n$msg"
        },
        {
          "type": 14,
          "divider": true,
          "spacing": 1
        },
${1}
        {
          "type": 10,
          "content": "-# :alarm_clock: $ts | :desktop: Source: $src"
        }
      ]
    }
  ]
}
EOF
  )

  _debug2 "payload" "$payload"

  if ! response="$(_post "$payload" "$webhook_url" "" "POST" "application/json")"; then
    _err "Failed to send Discord notification"
    return 1
  fi
  status_code="$(_http_status)"
  # an error page may echo the request URL, which carries the webhook token
  webhook_token="${DISCORD_WEBHOOK_URL##*/}"
  response="$(_hide_secret "$response" "${webhook_token%%\?*}")"
  _debug "status_code" "$status_code"
  _debug2 "response" "$response"
}
