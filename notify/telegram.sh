#!/usr/bin/env sh

# Telegram notify module for dciu.sh

# Required:
#TELEGRAM_BOT_APITOKEN=""
#TELEGRAM_BOT_CHATID=""
# Optional:
#TELEGRAM_BOT_URLBASE=""

telegram_send() {
  # Arguments: event, container name, image, old digest, new digest, mode, running state, message
  event="$1"
  container="$2"
  image="$3"
  old_digest="$4"
  new_digest="$5"
  mode="$6"
  running="$7"
  message="$8"

  # check required variables
  if [ -z "$TELEGRAM_BOT_APITOKEN" ]; then
    _err "You didn't specify a Telegram BOT API Token TELEGRAM_BOT_APITOKEN yet."
    return 1
  fi
  if [ -z "$TELEGRAM_BOT_CHATID" ]; then
    _err "You didn't specify a Telegram Chat id TELEGRAM_BOT_CHATID yet."
    return 1
  fi

  # set default API URL if not provided
  if [ -z "$TELEGRAM_BOT_URLBASE" ]; then
    TELEGRAM_BOT_URLBASE="https://api.telegram.org"
  fi

  # function to escape Telegram MarkdownV2 special characters
  escape_markdown() { printf "%s" "$1" | sed 's/\\/\\\\/g' | sed 's/\]/\\\]/g' | sed 's/\([_*[()~`>#+--=|{}.!]\)/\\\1/g'; }

  # escape dynamic values
  evt=$(escape_markdown "$event")
  cn=$(escape_markdown "$container")
  img=$(escape_markdown "$image")
  od=$(escape_markdown "${old_digest:-unknown}")
  nd=$(escape_markdown "${new_digest:-unknown}")
  rn=$(escape_markdown "$running")
  md=$(escape_markdown "$mode")
  # the message as a blockquote: MarkdownV2 quotes a line only when it starts with >, so every line gets one
  msg=$(escape_markdown "$message" | sed 's/^/>/')
  src=$(escape_markdown "$NOTIFY_SOURCE")

  # build message text with here-doc for POSIX compliance
  text=$(
    cat << EOF
*dciu\\.sh: ${evt}*
*📦 Container:* ${cn}
*💿 Image:* ${img}
*Old Digest:* \`${od}\`
    ⬇
*New Digest:* \`${nd}\`
*🏃‍♂️ Running:* ${rn}
*⚙ Mode:* ${md}
*📋 Message:*
${msg:->}
_🖥 Source:_ \`${src}\`
EOF
  )

  _debug2 "text" "$text"

  button_url=$(_escape_json "$IMAGE_REGISTRY_URL")

  _debug "button_url" "$button_url"

  # a link button to the image's page, named after the site it opens (the link's host and port, without a login and
  # a leading www.); none when there is no page to link to
  reply_markup_field=""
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
    button_label=$(_escape_json "$button_label")
    reply_markup_field=",
  \"reply_markup\":{\"inline_keyboard\":[[{\"text\":\"$button_label\",\"url\":\"$button_url\"}]]}"
  fi

  _debug2 "reply_markup_field" "$reply_markup_field"

  bot_api_url="$TELEGRAM_BOT_URLBASE/bot$TELEGRAM_BOT_APITOKEN/sendMessage"
  _secure_debug "bot_api_url" "$bot_api_url"

  _telegram_post "$reply_markup_field" || return 1
  # Telegram refuses the whole message for a button link it doesn't accept (e.g. a host without a dot): once more
  # without the button, and that answer decides
  if [ "$status_code" = 400 ] && [ -n "$reply_markup_field" ]; then
    case "$response" in
      *"button URL"* | *BUTTON_URL*)
        _info "Telegram refused the button's link $IMAGE_REGISTRY_URL, sending the notification without the button"
        _telegram_post "" || return 1
        ;;
    esac
  fi

  case "$status_code" in
    2[0-9][0-9]) return 0 ;;
  esac
  _err "Failed to send Telegram notification, HTTP status: $status_code"
  [ -z "$response" ] || _err "$response"
  return 1
}

# reply_markup_field: send the message text to TELEGRAM_BOT_CHATID (with that field after parse_mode, or none) via
# bot_api_url; sets status_code and response (the bot token hidden). 1 when the request could not be sent
_telegram_post() {
  payload=$(
    cat << EOF
{
  "chat_id":"$(_escape_json "$TELEGRAM_BOT_CHATID")",
  "text":"$(_escape_json "$text")",
  "parse_mode":"MarkdownV2"$1
}
EOF
  )

  _debug2 "payload" "$payload"

  if ! response="$(_post "$payload" "$bot_api_url" "" "POST" "application/json")"; then
    _err "Failed to send Telegram notification"
    return 1
  fi
  status_code="$(_http_status)"
  # an error page may echo the request URL, which carries the bot token
  response="$(_hide_secret "$response" "$TELEGRAM_BOT_APITOKEN")"
  _debug "status_code" "$status_code"
  _debug2 "response" "$response"
}
