#requires -Version 7.0
<#
.SYNOPSIS
    Fast structural guard for Russian UI localization of PQ Control Android strings.xml (CANONR-1103).
.DESCRIPTION
    Validates res/values-ru/strings.xml XML integrity, completeness of all 474 baseline keys,
    Cyrillic coverage with a narrow explicit allowlist,
    canonical glossary spot-checks, format-specifier parity across all 240 parameterized entries,
    house style (.., plain hyphen -, Russian yo), preservation of technical proper nouns, and
    provable-failable negative fixtures. Also guards CANONR-1105 Kotlin slices (Workers, Limits,
    Remote Build, Smart Notifications) against English leaks, missing Russian/protocol tokens,
    house-style regressions, and e-for-yo regressions. Also guards CANONR-1106 Kotlin slices
    (Triage Deck & Policies, Device-Test Sign-Off, Share Sheet, Mobile Spec & Report Readers, plus
    matching MainActivity.kt and PqControlViewModel.kt messages). Also guards CANONR-1107 Kotlin slices
    (Voice Capture, Inline Dictation, Delivery Tracker, Quick Entry, Notification Channel, and
    INBOX-PACKET delivery status labels). Also guards CANONR-1108 Kotlin slices (Remote Sessions,
    Interactive Terminal/Chat, Guided Skill & Script Runner, Mobile Test Lab & Stage Viewer,
    TLS error sources) plus a final whole-app Russian UI regression sweep across every Kotlin file
    under app/src/main/java/com/sza/pqcontrol/. Runs in-process with zero Gradle execution.
    Cases:
      1  XML parse integrity, UTF-8 without BOM, and all 474 baseline keys
      2  Cyrillic coverage with narrow allowlist and canonical glossary spot-checks
      3  format-specifier arity/type parity across all 240 entries and zero unescaped apostrophes
      4  house style (no ..., em/en-dash, or e-for-yo regressions) and preserved proper nouns
      5  provable-failable negative fixtures (English leak, dropped format spec, house style, missing key, bad XML)
      6  CANONR-1105 Kotlin slice: Live Workers and Subscriptions & Limits
      7  CANONR-1105 Kotlin slice: Remote Build, APK Installer, and Smart Notifications
      8  provable-failable negative fixtures for Kotlin slice guard
      9  CANONR-1106 Kotlin slice: Triage Deck, Policies, Device-Test Sign-Off, and Share Sheet
      10 CANONR-1106 Kotlin slice: Mobile Spec & Report Readers, MainActivity/ViewModel, and negative fixtures
      11 CANONR-1104 Kotlin slice: core shell, offline banner, pairing/bridge, Home, and Projects/Queues
      12 CANONR-1104 wire protocol verbs, route keys, protocol outcomes, and PC menu invariance
      13 provable-failable negative fixtures for CANONR-1104 Kotlin slice guard
      14 CANONR-1107 Kotlin slice: voice capture, permission policy, delivery tracking, quick entry, and UI
      15 CANONR-1107 protocol, schema, routing lexicon, resource-backed files, and ViewModel invariance
      16 provable-failable negative fixtures for CANONR-1107 Kotlin slice guard
      17 CANONR-1108 Kotlin slice: Remote Sessions & Interactive Terminal/Chat (10 files)
      18 CANONR-1108 Kotlin slice: Guided Skill & Script Runner (5 files)
      19 CANONR-1108 Kotlin slice: Mobile Test Lab & Stage Viewer plus TLS error sources
      20 CANONR-1108 protocol/safety invariance and whole-app Russian UI regression sweep
      21 provable-failable negative fixtures for CANONR-1108 slices and whole-app sweep guard
#>
[CmdletBinding()]
param()

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot '_pqshell-android-text.ps1')

$repoRoot = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\..'))
$androidRoot = Join-Path $repoRoot 'tools\harness\portfolio\android'
$resRoot = Join-Path $androidRoot 'app\src\main\res'
$stringsPath = Join-Path $resRoot 'values-ru\strings.xml'

$run = 0; $passed = 0; $failed = 0
$clock = [Diagnostics.Stopwatch]::StartNew()

$script:ExpectedKeys = @(
    "app_name", "nav_home", "nav_projects", "nav_workers", "nav_limits", "nav_settings",
    "banner_offline_cached", "banner_offline_empty", "banner_last_updated", "banner_connecting", "banner_syncing_queue", "banner_queued_detail", "action_quick_task",
    "action_voice_task", "action_queue_task", "action_cancel", "action_close", "action_open_triage", "action_open_sessions",
    "action_build_deliver", "action_start_session", "action_pair_bridge", "projects_search_hint", "projects_filter_all", "projects_filter_runnable",
    "projects_filter_stalled", "projects_filter_unbuilt", "projects_filter_nightly_red", "projects_sort_default", "projects_sort_name", "projects_sort_runnable",
    "projects_sort_unbuilt", "projects_count_summary", "projects_empty_filtered", "projects_clear_filters", "queue_back_to_projects", "queue_action_refresh",
    "queue_action_pin", "queue_action_hold", "queue_action_release", "queue_action_run_now", "queue_offline_readonly_notice", "queue_empty_tickets",
    "state_active", "state_paused", "state_stopped", "state_offline", "empty_projects", "empty_queue",
    "empty_workers", "empty_limits", "workers_slot_badge", "workers_elapsed_label", "workers_heartbeat_age_label", "workers_waiting_for_steps",
    "workers_jump_to_latest", "workers_jump_to_latest_unread", "workers_action_stop_after_pass", "workers_stop_after_pass_requested", "workers_action_force_kill", "workers_offline_readonly_notice",
    "force_kill_step1_title", "force_kill_step1_body", "force_kill_step1_confirm", "force_kill_step2_title", "force_kill_step2_body", "force_kill_step2_wait",
    "force_kill_step2_confirm", "force_kill_high_risk_note", "limits_screen_title", "limits_summary_ready", "limits_summary_held", "limits_summary_off",
    "limits_action_clear_limit", "limits_clearing_label", "limits_offline_readonly_notice", "clear_limit_dialog_title", "clear_limit_dialog_body", "section_packages",
    "section_release_ready", "section_waiting", "section_offline_queue", "settings_theme", "settings_theme_system", "settings_theme_light",
    "settings_theme_dark", "settings_size", "settings_size_compact", "settings_size_ordinary", "settings_size_large", "settings_bridge_status",
    "settings_bridge_unpaired", "settings_bridge_revoked", "settings_bridge_reconnect", "settings_bridge_unpair", "settings_bridge_repair", "settings_build_note",
    "pairing_dialog_title", "pairing_guide_heading", "pairing_guide_step_1", "pairing_guide_step_2", "pairing_guide_step_3", "pairing_mode_qr",
    "pairing_mode_manual", "pairing_scan_qr", "pairing_qr_uri_label", "pairing_qr_uri_hint", "pairing_field_public_host", "pairing_field_lan_address",
    "pairing_field_port", "pairing_field_fingerprint", "pairing_field_code", "pairing_in_progress", "pairing_action_pair_now", "pairing_error_expired",
    "home_pair_prompt", "home_refresh", "home_steering_title", "home_action_pause", "home_action_resume", "home_action_stop",
    "home_pending_badge", "home_quotas_title", "home_view_limits", "home_nightly_title", "home_nightly_empty", "home_nightly_summary",
    "home_stop_sheet_title", "home_stop_sheet_body", "home_stop_sheet_confirm", "capture_title", "capture_project_label", "capture_text_label",
    "capture_text_hint", "capture_queued_confirmation", "capture_validation_empty", "build_sheet_title", "build_safety_note", "build_stage_queued",
    "build_stage_waiting_token", "build_stage_building", "build_stage_delivering", "build_stage_ready", "build_stage_failed", "build_action_start",
    "build_action_retry", "build_action_open", "build_action_install", "build_ready_badge", "build_sha256_verified", "build_sha256_failed_notice",
    "build_grant_missing_notice", "build_permission_jit_notice", "build_offline_notice", "notif_section_title", "notif_master_label", "notif_master_subtitle",
    "notif_permission_prompt_note", "notif_action_enable_prompt", "notif_action_open_settings", "notif_channels_heading", "notif_channel_red_nightly", "notif_channel_red_nightly_desc",
    "notif_channel_stalled_workers", "notif_channel_stalled_workers_desc", "notif_channel_provider_limits", "notif_channel_provider_limits_desc", "notif_channel_store_crash", "notif_channel_store_crash_desc",
    "notif_channel_build_ready", "notif_channel_build_ready_desc", "notif_channel_session_waiting", "notif_channel_session_waiting_desc", "notif_channel_owner_questions", "notif_channel_owner_questions_desc",
    "notif_quiet_hours_title", "notif_quiet_hours_wrap_note", "notif_quiet_hours_same_day_note", "notif_quiet_start_label", "notif_quiet_end_label", "notif_sync_title",
    "notif_sync_toggle_label", "notif_sync_interval_summary", "notif_battery_doze_note", "notif_action_battery_settings", "triage_screen_title", "triage_action_back",
    "triage_action_refresh", "triage_filter_all", "triage_tab_approvals", "triage_tab_questions", "triage_tab_owner_actions", "triage_tab_device_tests",
    "triage_offline_required", "triage_offline_banner_detail", "triage_unblocks_count", "triage_read_full_spec", "triage_read_spec", "triage_action_approve",
    "triage_action_request_changes", "triage_action_reject", "triage_action_done", "triage_action_defer", "triage_badge_deferred", "triage_badge_recommended",
    "triage_label_what_it_is", "triage_label_who_needs_it", "triage_label_what_user_will_see", "triage_label_not_included", "triage_label_size_and_risk", "triage_label_open_choices",
    "triage_label_what_unlocks", "triage_label_linked_tickets", "triage_shared_question_banner", "triage_dictate_feedback", "triage_request_changes_note", "triage_confirm_approve_title",
    "triage_confirm_approve_body", "triage_confirm_approve_button", "triage_request_changes_title", "triage_request_changes_hint", "triage_request_changes_submit", "triage_reject_title",
    "triage_reject_hint", "triage_reject_submit", "triage_owner_done_title", "triage_owner_done_label", "triage_owner_done_hint", "triage_owner_done_submit",
    "triage_empty_approvals", "triage_empty_questions", "triage_empty_owner_actions", "triage_empty_device_tests", "reader_spec_title", "reader_reports_title",
    "reader_action_back", "reader_action_refresh", "reader_action_close", "reader_offline_badge", "reader_offline_spec_notice", "reader_offline_report_notice",
    "reader_updated_at", "reader_section_images", "reader_section_voice", "reader_section_timeline", "reader_timeline_summary", "reader_image_open_lightbox",
    "reader_image_reset_zoom", "reader_image_offline_hint", "reader_image_decode_failed", "reader_voice_play", "reader_voice_pause", "reader_voice_loading",
    "reader_voice_unavailable_offline", "reader_voice_error", "reader_report_tab_daily_watch", "reader_report_tab_nightly", "reader_report_tab_releases", "reader_report_evaluated_at",
    "reader_report_new_badge", "reader_report_no_alerts", "reader_report_empty", "reader_report_unreadable_title", "reader_report_nightly_failures", "reader_report_ledger_behind",
    "reader_report_recent_changes", "reader_report_limits", "reader_report_unpublished_prefix", "action_live_sessions", "sessions_screen_title", "sessions_waiting_badge",
    "sessions_waiting_count_pill", "sessions_action_attach", "sessions_action_attaching", "sessions_action_attached", "sessions_action_detach_view", "sessions_empty_active",
    "sessions_empty_filtered", "sessions_search_hint", "sessions_launcher_title", "sessions_launcher_runtime_heading", "sessions_launcher_preset_heading", "sessions_launcher_prompt_label",
    "sessions_launcher_prompt_hint", "sessions_launcher_dictate_prompt", "sessions_launcher_submit", "sessions_launcher_submitting", "sessions_launcher_pc_persistence_note", "sessions_offline_guidance_title",
    "sessions_offline_guidance_body", "sessions_grant_missing_title", "sessions_grant_missing_no_self_widen", "sessions_auth_rejected_title", "sessions_attached_preview_heading", "sessions_desktop_stays_alive_note",
    "sessions_two_pane_hint", "sessions_quick_bar_label", "sessions_view_chat_stream", "sessions_view_raw_terminal", "sessions_chat_empty", "sessions_raw_empty",
    "sessions_raw_dropped_notice", "sessions_jump_to_latest", "sessions_jump_to_latest_unread", "sessions_tool_pill_expand", "sessions_tool_pill_collapse", "sessions_reply_hint",
    "sessions_reply_send", "sessions_reply_sending", "sessions_reply_dictate", "sessions_action_interrupt", "sessions_action_stop", "sessions_stop_confirm_title",
    "sessions_stop_confirm_body", "sessions_stop_confirm_button", "action_skills_scripts", "runner_screen_title", "runner_security_policy_safe_only", "runner_security_policy_pc_enabled",
    "runner_no_raw_shell_badge", "runner_action_refresh", "runner_action_refreshing", "runner_search_hint", "runner_offline_readonly_title", "runner_offline_readonly_body",
    "runner_empty_catalog", "runner_empty_filtered", "runner_badge_pc_confirm", "runner_badge_double_confirm", "runner_badge_release_blocked", "runner_params_none",
    "runner_params_count", "runner_action_configure_run", "runner_action_blocked", "runner_action_run_now", "runner_action_review_confirm", "runner_action_starting",
    "runner_action_open_session", "runner_pc_confirm_note", "runner_double_confirm_note", "runner_picker_project_heading", "runner_picker_ticket_heading", "runner_confirm_step1_title",
    "runner_confirm_step1_body", "runner_confirm_step1_button", "runner_confirm_step2_title", "runner_confirm_step2_body", "runner_confirm_step2_wait", "runner_confirm_step2_button",
    "runner_monitor_heading", "runner_monitor_empty", "runner_output_waiting", "runner_output_truncated", "action_test_lab", "lab_screen_title",
    "lab_action_refresh", "lab_action_refreshing", "lab_action_owner_hold", "lab_action_release_hold", "lab_action_wake", "lab_action_sleep",
    "lab_action_screenshot", "lab_action_retry", "lab_search_hint", "lab_summary_awake", "lab_summary_sleeping", "lab_summary_leased",
    "lab_summary_held", "lab_empty_targets", "lab_empty_filtered", "lab_two_pane_hint", "lab_lease_holder_prefix", "lab_offline_guidance_title",
    "lab_high_risk_grant_title", "lab_everyday_grant_title", "lab_grant_no_self_widen", "lab_personal_device_note", "lab_safety_footer_note", "lab_screenshot_captured_at",
    "lab_screenshot_loading", "lab_screenshot_refreshing", "lab_screenshot_refresh", "lab_screenshot_reset_zoom", "lab_screenshot_zoom_in", "lab_screenshot_zoom_out",
    "lab_screenshot_decode_failed", "lab_screenshot_on_demand_note", "device_test_check_heading", "device_test_age_label", "device_test_action_pass", "device_test_action_fail",
    "device_test_sheet_title", "device_test_notes_label", "device_test_notes_hint", "device_test_attach_screenshot", "device_test_remove_screenshot", "device_test_submit_pass",
    "device_test_submit_fail", "device_test_queue_pass", "device_test_queue_fail", "device_test_submitting", "device_test_offline_queue_notice", "device_test_queued_banner",
    "device_test_flush_now", "device_test_flushing", "device_test_badge_queued", "device_test_badge_sending", "device_test_badge_retry", "device_test_badge_sent",
    "share_sheet_title", "share_option_new_task", "share_option_new_task_desc", "share_option_attach_test", "share_option_attach_test_desc", "share_pick_image_hint",
    "share_no_active_tests", "share_empty_error", "voice_sheet_title", "voice_mode_online", "voice_mode_offline", "voice_phase_ready",
    "voice_phase_recording", "voice_phase_paused", "voice_phase_finalizing", "voice_phase_review", "voice_phase_error", "voice_action_record",
    "voice_action_pause", "voice_action_resume", "voice_action_finish", "voice_action_rerecord", "voice_open_app_settings", "voice_type_task_instead",
    "voice_only_fallback_notice", "voice_transcript_label", "voice_transcript_hint", "voice_release_guardrail_banner", "voice_ambiguous_project_hint", "voice_routing_project_label",
    "voice_project_auto", "voice_pin_ticket", "voice_submit_send", "voice_submit_queue", "voice_submitting", "voice_delivery_status_heading",
    "voice_flush_now", "voice_inline_title", "voice_inline_default_field", "voice_inline_no_ticket_note", "voice_inline_insert", "voice_inline_type_instead",
    "action_read_spec", "action_triage_inbox", "home_reports_title", "home_action_daily_watch", "home_action_nightly_report", "home_action_releases_report",
    "home_nightly_view_report", "widget_voice_task_title", "widget_voice_task_subtitle", "shortcut_dictate_task_short", "shortcut_dictate_task_long", "tile_voice_task_label",
    "tile_voice_task_subtitle", "voice_phase_undo_countdown", "voice_undo_countdown_title", "voice_undo_action", "voice_edit_action", "voice_send_now_action",
    "voice_delivery_status_sheet_title", "voice_delivery_status_empty", "settings_quick_voice_title", "settings_quick_voice_undo_desc", "settings_quick_voice_undo_off", "settings_quick_voice_undo_seconds"
)

$script:ExpectedFormatSpecs = @{
    "build_msg_project_no_delivery" = @('%1$s')
    "build_msg_platform_android" = @('%1$s')
    "build_msg_platform_other" = @('%1$s')
    "build_msg_artifacts_no_apk" = @('%1$s')
    "build_msg_release_argument" = @('%1$s')
    "build_msg_install_uri_failed" = @('%1$s')
    "build_msg_install_uri_scheme" = @('%1$s')
    "build_msg_hash_failed" = @('%1$s')
    "build_msg_remote_failed" = @('%1$s')
    "build_msg_unsafe_artifact_named" = @('%1$s')
    "build_msg_downloading" = @('%1$s')
    "build_msg_sha_mismatch" = @('%1$s', '%2$s')
    "lab_msg_id_too_long" = @('%1$d')
    "lab_age_seconds" = @('%1$d')
    "lab_age_minutes" = @('%1$d')
    "lab_age_hours" = @('%1$d', '%2$d')
    "lab_age_days" = @('%1$d', '%2$d')
    "lab_state_with_hold" = @('%1$s')
    "lab_msg_held_note" = @('%1$s')
    "lab_msg_refusal_guidance" = @('%1$s')
    "lab_msg_action_wake" = @('%1$s')
    "lab_msg_action_sleep" = @('%1$s')
    "lab_msg_no_wake" = @('%1$s')
    "lab_msg_no_sleep" = @('%1$s')
    "lab_msg_no_screenshot" = @('%1$s')
    "lab_msg_sleeping_capture" = @('%1$s')
    "lab_msg_secure_window" = @('%1$s')
    "lab_msg_offline_action" = @('%1$s')
    "lab_msg_wake_first" = @('%1$s')
    "lab_msg_target_offline" = @('%1$s')
    "lab_msg_hold_on" = @('%1$s')
    "lab_msg_hold_off" = @('%1$s')
    "lab_msg_power_skipped" = @('%1$s')
    "lab_msg_wake_requested" = @('%1$s')
    "lab_msg_slept_mb" = @('%1$s', '%2$d')
    "lab_msg_slept" = @('%1$s')
    "lab_msg_server_memory_freed" = @('%1$s')
    "lab_msg_bad_image_format" = @('%1$s')
    "lab_msg_screenshot_too_big" = @('%1$d')
    "lab_pool_stale" = @('%1$s', '%2$d')
    "lab_lease_held_for" = @('%1$s')
    "lab_meta_os" = @('%1$s')
    "lab_state_description" = @('%1$s', '%2$s')
    "build_download_progress" = @('%1$d', '%2$d', '%3$d')
    rd_daily_overdue_hours = @('%1$d')
    rd_daily_last_run = @('%1$d')
    rd_days_short = @('%1$s')
    rd_hours_short = @('%1$s')
    rd_dur_seconds = @('%1$s')
    rd_dur_hours_minutes = @('%1$d', '%2$d')
    rd_dur_minutes_seconds = @('%1$d', '%2$d')
    rd_exit_code = @('%1$d')
    tr_queue_dir_failed = @('%1$s')
    tr_queue_replace_failed = @('%1$s')
    tr_queue_save_failed = @('%1$s')
    tr_queue_checksum = @('%1$s')
    tr_report_unparsed = @('%1$s')
    tr_decision_unparsed = @('%1$s')
    tr_screenshot_size = @('%1$d')
    tr_dt_shot_count = @('%1$d')
    tr_dt_recorded = @('%1$s', '%2$s', '%3$s')
    tr_dt_queued = @('%1$s', '%2$s')
    tr_stale_reason = @('%1$s')
    tr_stale_ticket = @('%1$s')
    tr_flush_partial = @('%1$d', '%2$d', '%3$d')
    tr_flush_deferred = @('%1$d')
    tr_flush_done = @('%1$d')
    tr_size_kb = @('%1$d', '%2$s')
    tr_cached_deck = @('%1$s')
    tr_approved = @('%1$s', '%2$s')
    tr_changes_requested = @('%1$s')
    tr_rejected = @('%1$s')
    tr_answer_applied = @('%1$d', '%2$s')
    tr_answer_recorded = @('%1$s')
    tr_answer_partial = @('%1$d', '%2$d', '%3$s')
    tr_marked_done = @('%1$s')
    tr_deferred = @('%1$s')
    tr_tab_cd_groups = @('%1$s', '%2$d', '%3$d')
    alert_red_nightly_title = @('%1$s')
    alert_red_nightly_body = @('%1$s')
    alert_red_nightly_body_count = @('%1$s', '%2$d')
    alert_stalled_worker_title = @('%1$s')
    alert_stalled_worker_body_default = @('%1$s', '%2$s')
    alert_worker_stream_title = @('%1$s', '%2$s')
    alert_worker_stream_body_default = @('%1$s')
    alert_provider_limit_title = @('%1$s')
    alert_provider_limit_body_default = @('%1$s')
    alert_store_title_default = @('%1$s')
    alert_store_body_default = @('%1$s')
    alert_store_stream_title_default = @('%1$s')
    alert_store_stream_body_default = @('%1$s')
    alert_build_ready_title = @('%1$s')
    alert_build_ready_body = @('%1$s')
    alert_session_waiting_title_project = @('%1$s')
    alert_session_waiting_body_interactive = @('%1$s')
    alert_session_waiting_body_list = @('%1$s')
    alert_owner_part_approvals = @('%1$d')
    alert_owner_part_questions = @('%1$d')
    alert_owner_part_actions = @('%1$d')
    alert_owner_body = @('%1$s')
    sessions_waiting_count_a11y = @('%1$d')
    settings_bridge_connected = @('%1$s', '%2$s', '%3$d', '%4$s')
    settings_bridge_connecting = @('%1$s')
    vm_share_queued_with_images = @('%1$s', '%2$d')
    vm_share_queued = @('%1$s')
    vm_force_kill_confirm_blocked = @('%1$s')
    vm_paired_via = @('%1$s')
    vm_queued_offline_id = @('%1$s')
    vm_sent_to_pqshell = @('%1$s')
    vm_alert_opened_nightly_report = @('%1$s')
    vm_alert_opened_nightly_status = @('%1$s')
    vm_alert_opened_worker_slot = @('%1$s')
    vm_alert_opened_provider_limits = @('%1$s')
    vm_alert_session_waiting_unwired = @('%1$s')
    vm_opened_ticket_project = @('%1$s', '%2$s')
    vm_opened_ticket = @('%1$s')
    bridge_auth_request_error = @('%1$s')
    pairing_error_uri_prefix = @('%1$s')
    bridge_error_keystore_key_failed = @('%1$s')
    bridge_error_tls_connect_failed = @('%1$s')
    bridge_pair_rejected = @('%1$s')
    pairing_qr_preview_ready = @('%1$s', '%2$d', '%3$s')
    voice_stt_error_code = @('%1$d')
    voice_confirm_created_running = @('%1$s')
    voice_ticket_created = @('%1$s')
    voice_confirm_open_detail = @('%1$s')
    voice_record_start_failed = @('%1$s')
    voice_record_save_failed = @('%1$s')
    voice_stt_fallback_warning = @('%1$s')
    voice_ticket_running = @('%1$s')
    share_size_kb = @('%1$d')
    share_only_first_images = @('%1$d')
    share_skip_over_limit = @('%1$d', '%2$s')
    share_skip_reason = @('%1$d', '%2$s')
    share_skip_empty = @('%1$d')
    share_skip_packet_full = @('%1$d')
    share_skip_format = @('%1$d')
    share_skip_copy_failed = @('%1$d')
    share_screenshot_too_large = @('%1$s', '%2$s')
    share_size_mb = @('%1$d')
    duration_seconds = @('%1$d')
    duration_minutes = @('%1$d')
    duration_hours = @('%1$d')
    worker_reason_repeated_errors = @('%1$d')
    worker_reason_no_signal = @('%1$s', '%2$s')
    worker_stop_offline_slot = @('%1$s')
    worker_stop_requested = @('%1$s')
    grant_missing_everyday = @('%1$s')
    worker_stop_failed = @('%1$s', '%2$s')
    worker_kill_blocked = @('%1$s', '%2$s')
    worker_kill_sent = @('%1$s')
    grant_missing_high_risk = @('%1$s')
    worker_kill_rejected = @('%1$s', '%2$s')
    limit_reset_in = @('%1$s')
    limit_not_held = @('%1$s', '%2$s')
    limit_cleared = @('%1$s', '%2$s')
    limit_clear_failed = @('%1$s', '%2$s', '%3$s')
    projects_badge_stalled = @('%1$d')
    projects_badge_unbuilt = @('%1$d')
    steer_offline_readonly_action = @('%1$s', '%2$s')
    steer_done_pin = @('%1$s')
    steer_done_hold = @('%1$s')
    steer_done_release = @('%1$s')
    steer_done_run_now = @('%1$s')
    steer_grant_missing = @('%1$s')
    steer_failed = @('%1$s', '%2$s', '%3$s')
    home_grant_missing = @('%1$s')
    home_command_failed = @('%1$s', '%2$s')
    home_reset_hours = @('%1$d', '%2$d')
    home_reset_minutes = @('%1$d')
    home_reset_seconds = @('%1$d')
    home_banner_offline_updated = @('%1$s')
    home_online_via = @('%1$s')
    home_workers_active = @('%1$d')
    home_workers_stalled = @('%1$d')
    home_quota_summary = @('%1$d', '%2$d')
    home_quota_summary_off = @('%1$d')
    home_inbox_approvals = @('%1$d')
    home_inbox_questions = @('%1$d')
    home_inbox_actions = @('%1$d')
    home_inbox_tests = @('%1$d')
    home_inbox_inbox = @('%1$d')
    home_pending_a11y = @('%1$d')
    home_quota_a11y = @('%1$s')
    projects_ready_count = @('%1$d')
    projects_queue_summary = @('%1$d', '%2$d', '%3$d')
    queue_loaded_summary = @('%1$d', '%2$d')
    queue_filtered_loaded_summary = @('%1$d', '%2$d', '%3$d')
    projects_package_numbered = @('%1$d')
    "banner_offline_cached" = @('%1$s')
    "banner_syncing_queue" = @('%1$d')
    "banner_last_updated" = @('%1$s')
    "banner_queued_detail" = @('%1$d')
    "projects_count_summary" = @('%1$d', '%2$d')
    "workers_slot_badge" = @('%1$s')
    "workers_elapsed_label" = @('%1$s')
    "workers_heartbeat_age_label" = @('%1$s')
    "workers_jump_to_latest_unread" = @('%1$d')
    "force_kill_step1_body" = @('%1$s', '%2$s', '%3$s')
    "force_kill_step2_body" = @('%1$s', '%2$s')
    "force_kill_step2_wait" = @('%1$d')
    "limits_summary_ready" = @('%1$d')
    "limits_summary_held" = @('%1$d')
    "limits_summary_off" = @('%1$d')
    "clear_limit_dialog_body" = @('%1$s', '%2$s')
    "home_pending_badge" = @('%1$d')
    "home_nightly_summary" = @('%1$d', '%2$d', '%3$d')
    "home_stop_sheet_body" = @('%1$d')
    "notif_sync_interval_summary" = @('%1$d', '%2$d')
    "triage_unblocks_count" = @('%1$d')
    "triage_shared_question_banner" = @('%1$d')
    "triage_confirm_approve_body" = @('%1$d')
    "reader_updated_at" = @('%1$s')
    "reader_section_images" = @('%1$d')
    "reader_section_voice" = @('%1$d')
    "reader_section_timeline" = @('%1$d')
    "reader_timeline_summary" = @('%1$d', '%2$d', '%3$s')
    "reader_report_evaluated_at" = @('%1$s')
    "reader_report_unpublished_prefix" = @('%1$s')
    "sessions_waiting_count_pill" = @('%1$d')
    "sessions_raw_dropped_notice" = @('%1$d')
    "sessions_jump_to_latest_unread" = @('%1$d')
    "sessions_stop_confirm_body" = @('%1$s')
    "runner_params_count" = @('%1$d')
    "runner_confirm_step1_body" = @('%1$s', '%2$s', '%3$s')
    "runner_confirm_step2_body" = @('%1$s', '%2$s')
    "runner_confirm_step2_wait" = @('%1$d')
    "runner_output_truncated" = @('%1$d')
    "lab_summary_awake" = @('%1$d')
    "lab_summary_sleeping" = @('%1$d')
    "lab_summary_leased" = @('%1$d')
    "lab_summary_held" = @('%1$d')
    "lab_lease_holder_prefix" = @('%1$s')
    "lab_screenshot_captured_at" = @('%1$s')
    "device_test_age_label" = @('%1$s')
    "device_test_queued_banner" = @('%1$d')
    "share_option_attach_test_desc" = @('%1$d')
    "voice_release_guardrail_banner" = @('%1$s')
    "voice_ambiguous_project_hint" = @('%1$s')
    "voice_inline_title" = @('%1$s')
    "voice_undo_countdown_title" = @('%1$d')
    "settings_quick_voice_undo_seconds" = @('%1$d')
    "session_validate_prompt_too_long" = @('%1$d')
    "sessions_elapsed_seconds" = @('%1$d')
    "sessions_elapsed_minutes" = @('%1$d')
    "sessions_elapsed_hours_minutes" = @('%1$d', '%2$d')
    "sessions_elapsed_days_hours" = @('%1$d', '%2$d')
    "sessions_launch_started" = @('%1$s', '%2$s')
    "sessions_attach_connected" = @('%1$s')
    "sessions_banner_attach_failed" = @('%1$s')
    "sessions_chip_offline" = @('%1$s')
    "sessions_special_key_offline" = @('%1$s')
    "sessions_repo_state_notice" = @('%1$s')
    "sessions_filter_project_label" = @('%1$s')
    "sessions_sync_status_line" = @('%1$s', '%2$d')
    "sessions_launcher_target_with_ticket" = @('%1$s', '%2$s', '%3$s', '%4$s')
    "sessions_launcher_target_project" = @('%1$s', '%2$s')
    "sessions_launcher_label_required" = @('%1$s')
    "sessions_launcher_label_optional" = @('%1$s')
    "runner_policy_param_required" = @('%1$s')
    "runner_policy_param_too_long" = @('%1$s', '%2$d')
    "runner_policy_param_shell_chars" = @('%1$s')
    "runner_policy_param_control_chars" = @('%1$s')
    "runner_policy_enum_invalid" = @('%1$s', '%2$s')
    "runner_policy_bool_invalid" = @('%1$s')
    "runner_policy_int_invalid" = @('%1$s')
    "runner_policy_token_wildcard" = @('%1$s')
    "runner_policy_token_path_chars" = @('%1$s')
    "runner_policy_token_control_chars" = @('%1$s')
    "runner_policy_token_shell_chars" = @('%1$s')
    "runner_refresh_loaded" = @('%1$d', '%2$d')
    "runner_blocked_one_way_release" = @('%1$s')
    "runner_blocked_arbitrary_shell" = @('%1$s')
    "runner_blocked_undiscovered" = @('%1$s', '%2$s')
    "runner_confirm_blocked_restart" = @('%1$s', '%2$s')
    "runner_offline_reconnect_run" = @('%1$s')
    "runner_repo_refused_one_way_release" = @('%1$s')
    "runner_repo_refused_arbitrary_shell" = @('%1$s')
    "runner_repo_refused_undiscovered" = @('%1$s', '%2$s')
    "runner_repo_double_confirm_required" = @('%1$s', '%2$s')
    "runner_repo_offline_run" = @('%1$s')
    "runner_repo_started_item" = @('%1$s')
    "runner_repo_grant_high_risk" = @('%1$s')
    "runner_repo_grant_read_only" = @('%1$s')
    "runner_project_chip" = @('%1$s')
    "runner_string_placeholder" = @('%1$s')
    "runner_confirm_params_line" = @('%1$s')
    "runner_exit_code_suffix" = @('%1$d')
}

$script:LatinAllowlist = @{
    "app_name" = "PQ Control"
    "pairing_qr_uri_hint" = "pqshell-pair://v1?.."
}

$script:YoRegressionPattern = '(?i)\b(еще|отчет\w*|отсчет\w*|удаленн(?:ый|ая|ое|ые|ого|ому|ым|ом|ую|ой|ых|ыми)|удален|надежн\w*|истек|остается|прервется|начнется|перейдет|вернется|подтвержден(?:ный|ая|ое|ые)?|запрещен(?:ный|ая|ое|ые)?|прикреплен(?:ный|ая|ое|ые)?|включен(?:ный|ая|ое|ые)?|отключен(?:ный|ая|ое|ые)?|подключен(?:ный|ая|ое|ые)?|завершен(?:ный|ая|ое|ые)?|обновлен(?:ный|ая|ое|ые)?|сохранен(?:ный|ая|ое|ые)?|отклонен(?:ный|ая|ое|ые)?|ждет|идет|ведет|дает|создает|темн\w*|четк\w*|нечетк\w*|объем\w*|прием\w*)\b'

function Assert-That([bool]$Condition, [string]$Message) {
    if (-not $Condition) { throw $Message }
}

function Run-Case([string]$Name, [scriptblock]$Body) {
    $script:run++
    Write-Host -NoNewline "CASE  $Name ... "
    try {
        & $Body
        $script:passed++
        Write-Host 'PASS' -ForegroundColor Green
    }
    catch {
        $script:failed++
        Write-Host 'FAIL' -ForegroundColor Red
        Write-Host "      $($_.Exception.Message)" -ForegroundColor DarkRed
    }
}

function Test-RussianStringsXml(
    [string]$XmlText,
    [string[]]$RequiredKeys,
    [hashtable]$ExpectedFormatSpecs
) {
    $problems = [Collections.Generic.List[string]]::new()
    if ([string]::IsNullOrWhiteSpace($XmlText)) {
        $problems.Add('XML content is empty')
        return @($problems)
    }

    if ($XmlText.Contains('...')) { $problems.Add('contains forbidden ... ellipsis (use ..)') }
    if ($XmlText.Contains([char]0x2026)) { $problems.Add('contains forbidden U+2026 ellipsis (use ..)') }
    if ([regex]::IsMatch($XmlText, '[\u2013\u2014]')) { $problems.Add('contains forbidden en-dash or em-dash (use plain hyphen -)') }

    [xml]$doc = $null
    try {
        $doc = [xml]$XmlText
    }
    catch {
        $problems.Add("malformed XML: $($_.Exception.Message)")
        return @($problems)
    }

    $nodes = @($doc.resources.string)
    if ($nodes.Count -eq 0) {
        $problems.Add('no <string> entries found under <resources>')
        return @($problems)
    }

    $seen = @{}
    foreach ($node in $nodes) {
        $key = [string]$node.name
        $val = [string]$node.InnerText
        if ([string]::IsNullOrWhiteSpace($key)) {
            $problems.Add('string entry missing name attribute')
            continue
        }
        if ($seen.ContainsKey($key)) {
            $problems.Add("duplicate key: $key")
            continue
        }
        $seen[$key] = $val

        if ([string]::IsNullOrWhiteSpace($val)) {
            $problems.Add("empty value for key: $key")
            continue
        }
        if ($script:LatinAllowlist.ContainsKey($key)) {
            if ($val -ne $script:LatinAllowlist[$key]) {
                $problems.Add("allowlisted key $key changed: expected '$($script:LatinAllowlist[$key])', got '$val'")
            }
        }
        elseif ($val -notmatch '[\u0400-\u04FF]') {
            $problems.Add("no Cyrillic text in user-facing key: $key = $val")
        }

        $actualSpecs = @([regex]::Matches($val, '%(\d+\$)?[sdfoe]') | ForEach-Object { $_.Value })
        if ($ExpectedFormatSpecs.ContainsKey($key)) {
            $expStr = ($ExpectedFormatSpecs[$key] -join ',')
            $actStr = ($actualSpecs -join ',')
            if ($actStr -ne $expStr) {
                $problems.Add("format specifier mismatch in $key : expected [$expStr], got [$actStr]")
            }
        }
        elseif ($actualSpecs.Count -gt 0) {
            $problems.Add("unexpected format specifier in $key : [$($actualSpecs -join ',')]")
        }

        if ($val -match "(?<!\\)'") {
            $problems.Add("unescaped apostrophe in $key")
        }
        if ($val -match '(?i)approve\s+all|approveall|batchapprove') {
            $problems.Add("forbidden batch approval token in $key")
        }
        if ([regex]::IsMatch($val, $script:YoRegressionPattern)) {
            $hit = ([regex]::Match($val, $script:YoRegressionPattern)).Value
            $problems.Add("possible e-for-yo regression in $key : $hit")
        }
    }

    foreach ($reqKey in $RequiredKeys) {
        if (-not $seen.ContainsKey($reqKey)) {
            $problems.Add("missing required key: $reqKey")
        }
    }

    return @($problems)
}

$rawBytes = [IO.File]::ReadAllBytes($stringsPath)
$rawXml = [IO.File]::ReadAllText($stringsPath, [Text.UTF8Encoding]::new($false))
$parsedXml = [xml]$rawXml
$entryMap = @{}
foreach ($n in @($parsedXml.resources.string)) {
    if (-not $entryMap.ContainsKey([string]$n.name)) {
        $entryMap[[string]$n.name] = [string]$n.InnerText
    }
}

Run-Case '1. XML parse integrity, UTF-8 no BOM, and all 474 baseline keys' {
    $hasBom = ($rawBytes.Length -ge 3 -and $rawBytes[0] -eq 0xEF -and $rawBytes[1] -eq 0xBB -and $rawBytes[2] -eq 0xBF)
    Assert-That (-not $hasBom) 'strings.xml must be UTF-8 without BOM'
    Assert-That (-not $rawXml.Contains("`r`n")) 'strings.xml must preserve LF line endings'
    $nodes = @($parsedXml.resources.string)
    Assert-That ($nodes.Count -ge 474) "expected >= 474 string entries, got $($nodes.Count)"
    $issues = @(Test-RussianStringsXml $rawXml $script:ExpectedKeys $script:ExpectedFormatSpecs)
    Assert-That ($issues.Count -eq 0) ("strings.xml validation failed: " + ($issues -join '; '))
}

Run-Case '2. Cyrillic coverage, narrow allowlist, and canonical glossary spot-checks' {
    $nonCyr = @()
    foreach ($kv in $entryMap.GetEnumerator()) {
        if ($script:LatinAllowlist.ContainsKey($kv.Key)) { continue }
        if ($kv.Value -notmatch '[\u0400-\u04FF]') { $nonCyr += "$($kv.Key)=$($kv.Value)" }
    }
    Assert-That ($nonCyr.Count -eq 0) ("non-allowlisted entries without Cyrillic: " + ($nonCyr -join ', '))
    $glossary = @{
        "nav_home" = "Главная"
        "nav_projects" = "Проекты"
        "nav_workers" = "Воркеры"
        "nav_limits" = "Лимиты"
        "nav_settings" = "Настройки"
        "state_active" = "Активно"
        "state_paused" = "На паузе"
        "state_stopped" = "Остановлено"
        "state_offline" = "Офлайн"
        "banner_connecting" = "Подключение.."
        "triage_offline_required" = "Требуется подключение к сети"
        "limits_screen_title" = "Подписки и лимиты"
        "notif_section_title" = "Умные уведомления"
        "notif_quiet_hours_title" = "Тихие часы"
        "reader_spec_title" = "Спецификация"
        "reader_reports_title" = "Отчёты"
    }
    foreach ($g in $glossary.GetEnumerator()) {
        Assert-That ($entryMap[$g.Key] -eq $g.Value) "glossary mismatch for $($g.Key): expected '$($g.Value)', got '$($entryMap[$g.Key])'"
    }
}

Run-Case '3. format-specifier parity across all 288 entries and zero unescaped apostrophes' {
    Assert-That ($script:ExpectedFormatSpecs.Count -eq 288) "expected 288 format spec entries, got $($script:ExpectedFormatSpecs.Count)"
    foreach ($kv in $script:ExpectedFormatSpecs.GetEnumerator()) {
        Assert-That ($entryMap.ContainsKey($kv.Key)) "missing format key: $($kv.Key)"
        $act = (@([regex]::Matches($entryMap[$kv.Key], '%(\d+\$)?[sdfoe]') | ForEach-Object { $_.Value }) -join ',')
        $exp = ($kv.Value -join ',')
        Assert-That ($act -eq $exp) "format mismatch for $($kv.Key): expected [$exp], got [$act]"
    }
    foreach ($kv in $entryMap.GetEnumerator()) {
        Assert-That ($kv.Value -notmatch "(?<!\\)'") "unescaped apostrophe in $($kv.Key)"
    }
}

Run-Case '4. house style and preserved technical proper nouns' {
    Assert-That (-not $rawXml.Contains('...')) 'strings.xml contains forbidden ... ellipsis'
    Assert-That (-not $rawXml.Contains([char]0x2026)) 'strings.xml contains forbidden U+2026 ellipsis'
    Assert-That (-not [regex]::IsMatch($rawXml, '[\u2013\u2014]')) 'strings.xml contains forbidden en/em-dash'
    $yoHits = @([regex]::Matches($rawXml, $script:YoRegressionPattern) | ForEach-Object { $_.Value })
    Assert-That ($yoHits.Count -eq 0) ("strings.xml has possible e-for-yo regressions: " + (($yoHits | Select-Object -Unique) -join ', '))
    Assert-That ($entryMap['app_name'] -eq 'PQ Control') 'app_name must stay PQ Control'
    Assert-That ($entryMap['pairing_qr_uri_hint'] -eq 'pqshell-pair://v1?..') 'pairing_qr_uri_hint must stay pqshell-pair://v1?..'
    Assert-That ($entryMap['build_grant_missing_notice'].Contains('PQShell -> External Control -> Device Grants')) 'build_grant_missing_notice must keep PC menu path'
    Assert-That ($entryMap['build_sha256_verified'].Contains('SHA-256')) 'build_sha256_verified must keep SHA-256'
    Assert-That ($entryMap['sessions_action_interrupt'].Contains('Ctrl+C')) 'sessions_action_interrupt must keep Ctrl+C'
    Assert-That ($entryMap['notif_battery_doze_note'].Contains('WorkManager')) 'notif_battery_doze_note must keep WorkManager'
    Assert-That ($entryMap['voice_only_fallback_notice'].Contains('.m4a')) 'voice_only_fallback_notice must keep .m4a'
}

Run-Case '5. provable-failable negative fixtures' {
    $badEnglish = $rawXml.Replace('<string name="nav_home">Главная</string>', '<string name="nav_home">Home</string>')
    $res1 = @(Test-RussianStringsXml $badEnglish $script:ExpectedKeys $script:ExpectedFormatSpecs)
    Assert-That (@($res1 | Where-Object { $_ -match 'no Cyrillic.*nav_home' }).Count -ge 1) "negative fixture 1 did not catch English leak: $($res1 -join '; ')"

    $badFormat = $rawXml.Replace('Показано %1$d из %2$d проектов', 'Показано %1$d проектов')
    $res2 = @(Test-RussianStringsXml $badFormat $script:ExpectedKeys $script:ExpectedFormatSpecs)
    Assert-That (@($res2 | Where-Object { $_ -match 'format specifier mismatch.*projects_count_summary' }).Count -ge 1) "negative fixture 2 did not catch dropped placeholder: $($res2 -join '; ')"

    $badStyle = $rawXml.Replace('Подключение..', "Подключение...$([char]0x2014)")
    $res3 = @(Test-RussianStringsXml $badStyle $script:ExpectedKeys $script:ExpectedFormatSpecs)
    Assert-That (@($res3 | Where-Object { $_ -match '\.\.\.' }).Count -ge 1 -and @($res3 | Where-Object { $_ -match 'em-dash' }).Count -ge 1) "negative fixture 3 did not catch house style violations: $($res3 -join '; ')"

    $badMissing = [regex]::Replace($rawXml, '\s*<string name="triage_offline_required">.*?</string>', '')
    $res4 = @(Test-RussianStringsXml $badMissing $script:ExpectedKeys $script:ExpectedFormatSpecs)
    Assert-That (@($res4 | Where-Object { $_ -match 'missing required key.*triage_offline_required' }).Count -ge 1) "negative fixture 4 did not catch missing key: $($res4 -join '; ')"

    $res5 = @(Test-RussianStringsXml '<resources><string name="nav_home">Главная</resources>' $script:ExpectedKeys $script:ExpectedFormatSpecs)
    Assert-That (@($res5 | Where-Object { $_ -match 'malformed XML' }).Count -ge 1) "negative fixture 5 did not catch malformed XML: $($res5 -join '; ')"
}

function Test-RussianKotlinSlice(
    [string]$Content,
    [string]$Label,
    [string[]]$RequiredTokens,
    [string[]]$ForbiddenTokens
) {
    $problems = [Collections.Generic.List[string]]::new()
    if ([string]::IsNullOrWhiteSpace($Content)) {
        $problems.Add("$Label : content is empty")
        return @($problems)
    }
    if ($Content.Contains('...')) { $problems.Add("$Label : contains forbidden ... ellipsis (use ..)") }
    if ($Content.Contains([char]0x2026)) { $problems.Add("$Label : contains forbidden U+2026 ellipsis (use ..)") }
    if ([regex]::IsMatch($Content, '[\u2013\u2014]')) { $problems.Add("$Label : contains forbidden en-dash or em-dash (use plain hyphen -)") }
    $yoHits = @([regex]::Matches($Content, $script:YoRegressionPattern) | ForEach-Object { $_.Value })
    if ($yoHits.Count -gt 0) {
        $problems.Add("$Label : possible e-for-yo regression: " + (($yoHits | Select-Object -Unique) -join ', '))
    }
    foreach ($req in $RequiredTokens) {
        if (-not $Content.Contains($req)) {
            $problems.Add("$Label : missing required token: $req")
        }
    }
    foreach ($bad in $ForbiddenTokens) {
        if ($Content.Contains($bad)) {
            $problems.Add("$Label : forbidden leaked English UI literal: $bad")
        }
    }
    return @($problems)
}

$ktSrcRoot = Join-Path $androidRoot 'app\src\main\java\com\sza\pqcontrol'

Run-Case '6. CANONR-1105 Kotlin slice: Live Workers and Subscriptions & Limits' {
    $checks = @(
        @{
            Rel = 'domain\workers\LiveWorkerModels.kt'
            Req = @('[В РАБОТЕ]', '[ТИХО]', '[ОШИБКА]', '[ОСТАНОВЛЕНО]', '[ПАУЗА]', '[ЛИМИТ]', '[ОЖИДАНИЕ]', 'Воркеры остановлены', 'Очередь на паузе', 'Лимит провайдера', 'отсчёт')
            Bad = @('"[LIVE]"', '"[QUIET]"', '"[ERROR]"', '"[STOPPED]"', '"[PAUSED]"', '"[IDLE]"', '"Workers Stopped"', '"Queue Paused"', '"Provider Limit"', 'No heartbeat for ')
        },
        @{
            Rel = 'domain\workers\LiveWorkerFeedStore.kt'
            Req = @('[ЭТАП]', '[ОШИБКА]', '[ШАГ]', '[ИНСТРУМЕНТ]', '[СИГНАЛ]', 'неизвестно', 'по умолчанию', 'Выполняется', '"workers.delta"', '"alerts.updated"')
            Bad = @('"[PHASE]"', '"[ERR]"', '"[STEP]"', '"[TOOL]"', '"[ALERT]"', 'ifBlank { "unknown" }', 'ifBlank { "default" }', 'ifBlank { "Running" }')
        },
        @{
            Rel = 'domain\workers\WorkerSteeringController.kt'
            Req = @('Остановить после прохода', 'Принудительно завершить', '"worker kill"', '"queue pause"', '"double-confirmation-too-close"', 'PQShell -> External Control', 'High-Risk Control')
            Bad = @('"Stop After Pass"', '"Force Kill"', 'Offline - reconnect to request Stop After Pass', 'Force Kill sent for slot')
        },
        @{
            Rel = 'ui\workers\LiveWorkersScreen.kt'
            Req = @('"портфолио"', '"активный проход"')
            Bad = @('ifBlank { "portfolio" }', 'ifBlank { "active pass" }')
        },
        @{
            Rel = 'domain\limits\ProviderLimitsController.kt'
            Req = @('"ticket release"', 'Сброс прямо сейчас', 'Сброс через ', '"Готов"', '"На лимите"', '"Выкл."', '[ГОТОВ]', '[ЛИМИТ]', '[ВЫКЛ]')
            Bad = @('"Reset due now"', '"Resets in ', '"Ready" to "[READY]"', '"Limit-Held" to "[LIMIT]"', '"Off" to "[OFF]"', 'Cleared limit hold for')
        }
    )
    $allIssues = [Collections.Generic.List[string]]::new()
    foreach ($c in $checks) {
        $text = Expand-PqKotlinText ([IO.File]::ReadAllText((Join-Path $ktSrcRoot $c.Rel), [Text.UTF8Encoding]::new($false)))
        $issues = @(Test-RussianKotlinSlice $text $c.Rel $c.Req $c.Bad)
        foreach ($i in $issues) { $allIssues.Add($i) }
    }
    Assert-That ($allIssues.Count -eq 0) ($allIssues -join '; ')
}

Run-Case '7. CANONR-1105 Kotlin slice: Remote Build, APK Installer, and Smart Notifications' {
    $checks = @(
        @{
            Rel = 'domain\build\RemoteBuildModels.kt'
            Req = @('"Ожидание"', '"В очереди"', '"Ожидание токена сборки"', '"Сборка"', '"Доставка"', '"Готово"', '"Ошибка"')
            Bad = @('IDLE("Idle")', 'QUEUED("Queued")', 'WAITING_FOR_BUILD_TOKEN("Waiting for build token")', 'BUILDING("Building")', 'DELIVERING("Delivering")', 'READY("Ready")', 'FAILED("Failed")')
        },
        @{
            Rel = 'domain\build\AndroidBuildEligibilityAndSafety.kt'
            Req = @('"build run"', '"build artifact"', 'Выберите Android-проект', 'Отклонён запрещённый аргумент релиза')
            Bad = @('Select an Android project before starting', 'Refused forbidden release, publish, or tag argument')
        },
        @{
            Rel = 'domain\build\ApkSha256Verifier.kt'
            Req = @('.sha256', 'удалён', 'SHA-256')
            Bad = @('Missing or invalid .sha256 integrity hash.', 'Downloaded APK file is missing or empty.')
        },
        @{
            Rel = 'domain\build\ApkInstallCoordinator.kt'
            Req = @('file://', 'content://$authority/', 'неизвестных источников', 'FileProvider URI')
            Bad = @("Allow 'Install unknown apps' for PQ Control", 'Cannot install APK before automatic SHA-256 verification succeeds.')
        },
        @{
            Rel = 'domain\build\RemoteBuildController.kt'
            Req = @('PQShell -> External Control -> Device Grants', 'High-Risk Control', 'SHA-256 проверен', 'Загрузка %1$s..', 'несовпадение SHA-256')
            Bad = @('Refused unsafe APK artifact filename.', 'Downloading $fileName..', 'SHA-256 verified and ready to install.', 'SHA-256 mismatch detected.')
        },
        @{
            Rel = 'ui\build\RemoteBuildDeliverSheet.kt'
            Req = @('Загрузка: %1$d / %2$d байт (%3$d%%)')
            Bad = @('"Downloading: ${state.downloadedBytes}')
        },
        @{
            Rel = 'domain\notifications\NotificationModels.kt'
            Req = @('pq_alerts_red_nightly', 'pq_alerts_stalled_workers', 'pq_alerts_provider_limits', 'pq_alerts_store_crash', 'pq_alerts_build_ready', 'pq_alerts_session_waiting', 'pq_alerts_owner_questions', 'Красные ночные прогоны', 'Застрявшие воркеры', 'Достигнуты лимиты провайдеров', 'Сбои в магазинах (Ежедневный обзор)', 'Сборки готовы к установке', 'Сессии ждут ответа', 'Вопросы и одобрения владельца')
            Bad = @('"Red Nightly Runs"', '"Stalled Workers"', '"Provider Limits Hit"', '"Builds Ready to Install"', '"Interactive Sessions Waiting"')
        },
        @{
            Rel = 'domain\notifications\AlertClassifier.kt'
            Req = @('Красный ночной прогон:', 'Воркер застрял:', 'Лимит провайдера:', 'Сборка готова:', 'Сессия ждёт ответа', 'Новые задачи ждут решения')
            Bad = @('"Nightly red:', '"Worker stalled:', '"Provider limit hit:', '"Build ready:', '"New owner items waiting"')
        },
        @{
            Rel = 'domain\notifications\NotificationPermissionPolicy.kt'
            Req = @('Уведомления заблокированы в настройках Android.', 'Главная панель, очереди и добавление задач')
            Bad = @('Notifications are blocked in Android settings.', 'Notification permission was declined.')
        },
        @{
            Rel = 'ui\notifications\NotificationSettingsSection.kt'
            Req = @('"-1ч"', '"-30м"', '"+30м"', '"+1ч"')
            Bad = @('"-1h"', '"-30m"', '"+30m"', '"+1h"')
        }
    )
    $allIssues = [Collections.Generic.List[string]]::new()
    foreach ($c in $checks) {
        $text = Expand-PqKotlinText ([IO.File]::ReadAllText((Join-Path $ktSrcRoot $c.Rel), [Text.UTF8Encoding]::new($false)))
        $issues = @(Test-RussianKotlinSlice $text $c.Rel $c.Req $c.Bad)
        foreach ($i in $issues) { $allIssues.Add($i) }
    }
    Assert-That ($allIssues.Count -eq 0) ($allIssues -join '; ')
}

Run-Case '8. provable-failable negative fixtures for Kotlin slice guard' {
    $sample = 'val badge = "[ОШИБКА]" // ok'
    $r1 = @(Test-RussianKotlinSlice ($sample + ' val bad = "Force Kill"') 'sample.kt' @('[ОШИБКА]') @('"Force Kill"'))
    Assert-That (@($r1 | Where-Object { $_ -match 'forbidden leaked English' }).Count -ge 1) "negative Kotlin fixture 1 did not catch English leak: $($r1 -join '; ')"

    $r2 = @(Test-RussianKotlinSlice 'val x = 1' 'sample.kt' @('[ГОТОВ]') @())
    Assert-That (@($r2 | Where-Object { $_ -match 'missing required token.*\[ГОТОВ\]' }).Count -ge 1) "negative Kotlin fixture 2 did not catch missing Russian token: $($r2 -join '; ')"

    $r3 = @(Test-RussianKotlinSlice 'val msg = "Еще один отчет..."' 'sample.kt' @() @())
    Assert-That (@($r3 | Where-Object { $_ -match '\.\.\.' }).Count -ge 1 -and @($r3 | Where-Object { $_ -match 'e-for-yo' }).Count -ge 1) "negative Kotlin fixture 3 did not catch house style/yo regressions: $($r3 -join '; ')"
}

Run-Case '9. CANONR-1106 Kotlin slice: Triage Deck, Policies, Device-Test Sign-Off, and Share Sheet' {
    $checks = @(
        @{
            Rel = 'triage\TriageDecisionPolicy.kt'
            Req = @('Для одобрения спецификаций', 'Массовое одобрение спецификаций запрещено', 'Укажите комментарий при запросе правок', 'Укажите наблюдаемый результат', 'Скриншот должен быть корректным изображением PNG, JPEG или WebP.')
            Bad = @('"Approval target ticket is required."', '"Batch strategic approvals are forbidden.', '"Feedback is required when requesting changes."', '"A rejection reason is required."', '"Answer text is required."', '"Project and ticket ID are required."', '"Screenshot must be a valid PNG, JPEG, or WebP image."')
        },
        @{
            Rel = 'triage\TriageBridgeRepository.kt'
            Req = @('Мост вернул пустой список разбора.', 'Мост не в сети.', 'Не совпала контрольная сумма вложения.', 'Мост вернул пустой отчёт.', '"triage list"', '"ticket reader"', '"ticket attachment"', '"report show"', '"approval decide"', '"quiz answer"', '"owner-action decide"', '"device-test decide"', '"stale-approval"', '"stale-owner-action"', '"stale-device-test"')
            Bad = @('"Bridge returned an empty triage deck."', '"Bridge is offline."', '"Bridge offline."', '"Attachment checksum mismatch."', '"Bridge returned an empty report."', '"Could not parse decision response:')
        },
        @{
            Rel = 'triage\OfflineDeviceTestQueueStore.kt'
            Req = @('Скриншот должен быть корректным изображением PNG, JPEG или WebP.', 'Не совпала контрольная сумма скриншота в очереди', 'Не удалось прочитать скриншот из очереди.')
            Bad = @('"Screenshot must be a valid PNG, JPEG, or WebP image."', '"Failed to create screenshot queue directory:', '"Failed to read queued screenshot."')
        },
        @{
            Rel = 'triage\InlineVoiceDictationSeam.kt'
            Req = @()
            Bad = @('"Voice dictation is not available yet.')
        },
        @{
            Rel = 'ui\triage\TriageDeckModels.kt'
            Req = @('Требуется подключение к сети', '"Веб"', '"Все"', '"Другое"')
            Bad = @('"Online connection required"', '"Approvals"', '"Questions"', '"Owner Actions"', '"Device Tests"', '"Web"', '"All"', '"Other"')
        },
        @{
            Rel = 'ui\triage\TriageDeckController.kt'
            Req = @('показан кэшированный разбор.', 'Одобрено:', 'Запрошены правки по', 'Отклонено:', 'Отмечено выполненным:', 'Отложено:', 'Комментарий к правкам', 'Причина отклонения', 'Наблюдаемый результат', 'Поставлено в офлайн-очередь на отправку.')
            Bad = @('showing cached triage deck.', '"Confirm approval from the bottom sheet first."', '"Approved ${card.ticketRef}', '"Open the Request Changes sheet first."', '"Requested changes on ', '"Rejected ${card.ticketRef}"', '"Marked ${card.ticketRef} Done"', '"Deferred ${card.ticketRef}"', '"Queued offline for delivery."')
        },
        @{
            Rel = 'ui\triage\TriageDeckScreen.kt'
            Req = @('групп: %2$d, тикетов: %3$d', '"Одобрения"', '"Вопросы"', '"Действия"', '"Тесты на устройствах"')
            Bad = @('${badge.count} groups, ${badge.secondaryCount} tickets')
        },
        @{
            Rel = 'ui\triage\DeviceTestSignOffModels.kt'
            Req = @('"< 1 д"', '"%1$s д"', '"Все"', '"Веб"', '"Другое"')
            Bad = @('"< 1d"', '"${floor(ageDays).toInt()}d"', 'ManualTestPlatformKind.ALL -> "All"', 'ManualTestPlatformKind.WEB -> "Web"', 'ManualTestPlatformKind.OTHER -> "Other"')
        },
        @{
            Rel = 'ui\triage\DeviceTestSignOffController.kt'
            Req = @('Заметки по тесту на устройстве', 'Пройдено', 'Не пройдено', 'В очереди офлайн:', 'Нет решений по тестам в очереди на отправку.', 'Решение удалено из очереди.')
            Bad = @('"Device test notes"', '"Open a device test sign-off sheet first."', '"Queued offline: $decisionLabel', '"No queued device test decisions to send."', '"Removed queued decision."')
        },
        @{
            Rel = 'ui\triage\DeviceTestSignOffScreen.kt'
            Req = @('R.string.device_test_action_pass', 'R.string.device_test_action_fail', '%1$d КБ - %2$s')
            Bad = @('if (item.decision == DeviceTestDecisionKind.PASS) "Pass" else "Fail"', '$sizeKb KB - ${draft.mimeType}')
        },
        @{
            Rel = 'share\ShareIntentParser.kt'
            Req = @('Неподдерживаемый тип данных.', 'Изображение #%1$d пропущено:', 'В переданных данных нет подходящего содержимого.', '%1$d КБ', '%1$d МБ')
            Bad = @('"Unsupported shared content type.', '"Skipped image #', '"Nothing usable was found', '"Selected image is empty."', '"$kb KB"', '"$mb MB"')
        },
        @{
            Rel = 'share\AndroidShareIntentExtractor.kt'
            Req = @('Не удалось открыть переданный файл.', 'Доступ к переданному файлу запрещён.', 'Не удалось прочитать переданный файл.')
            Bad = @('"Unable to open shared file."', '"Access to shared file was denied."', '"Unable to read shared file."')
        },
        @{
            Rel = 'ui\share\ShareIntentFlowController.kt'
            Req = @('Ключ проекта должен начинаться с латинской буквы', 'Введите краткое описание задачи перед постановкой в очередь.', 'Не удалось поставить задачу в очередь.')
            Bad = @('"Project key must start with a letter', '"Enter a short task description before queueing."', '"Failed to queue shared task."')
        }
    )
    $allIssues = [Collections.Generic.List[string]]::new()
    foreach ($c in $checks) {
        $text = Expand-PqKotlinText ([IO.File]::ReadAllText((Join-Path $ktSrcRoot $c.Rel), [Text.UTF8Encoding]::new($false)))
        $issues = @(Test-RussianKotlinSlice $text $c.Rel $c.Req $c.Bad)
        foreach ($i in $issues) { $allIssues.Add($i) }
    }
    Assert-That ($allIssues.Count -eq 0) ($allIssues -join '; ')
}

Run-Case '10. CANONR-1106 Kotlin slice: Mobile Spec & Report Readers, MainActivity/ViewModel, and negative fixtures' {
    $checks = @(
        @{
            Rel = 'reader\MarkdownSpecParser.kt'
            Req = @('"Статус"', '"Сложность"', '"Создано"', '"Этап"', '"Обрезано"', '"Просмотр"')
            Bad = @('addChip("View", "Truncated"')
        },
        @{
            Rel = 'reader\ReportSectionParser.kt'
            Req = @('Данные отчёта Ежедневного обзора недоступны.', 'Данные отчёта ночных прогонов недоступны.', 'Данные отчёта релизов недоступны.', '"Сегодня"', '"КРИТИЧНО"', '"КРАСНЫЙ"', '"УСТАРЕЛ"', '"ЗЕЛЁНЫЙ"', '"Проект"', '"Текущая"', '"Посл. сборка"', '"Не опубл."', '"Предупр."', '"Ошибок"')
            Bad = @('"Daily Watch report payload is unavailable."', '"Nightly report payload is unavailable."', '"Releases report payload is unavailable."', 'else -> "UNKNOWN"', 'ReportTableColumn("Repo"', 'ReportSummaryChip("Total"', 'ReportSummaryChip("Unpublished"')
        },
        @{
            Rel = 'reader\ReaderMediaMathAndPlayback.kt'
            Req = @('Голосовая запись недоступна офлайн.', 'Не удалось воспроизвести голосовую запись.', 'Ошибка воспроизведения.', 'Не удалось перемотать запись.')
            Bad = @('"Audio playback engine is not configured."', '"Voice clip unavailable offline.', '"Unable to play voice clip."', '"Missing voice clip name."', '"Playback failed."', '"Seek failed."')
        },
        @{
            Rel = 'ui\reader\SpecAndReportReaderController.kt'
            Req = @('"%1$s с"', '"агент"', 'Офлайн - показана кэшированная спецификация только для чтения.', 'Спецификация недоступна.', 'Скриншот недоступен офлайн.', 'Офлайн - показан кэшированный отчёт только для чтения.', 'Отчёт недоступен.')
            Bad = @('return "0s"', 'else -> "agent"', '"Offline - showing cached specification read-only."', '"Specification is unavailable."', '"Screenshot unavailable offline.', '"Offline - showing cached report read-only."', '"Report is unavailable."')
        },
        @{
            Rel = 'ui\reader\AndroidMediaPlayerVoiceEngine.kt'
            Req = @('Голосовая запись не подготовлена.')
            Bad = @('"Voice clip is not prepared."')
        },
        @{
            Rel = 'ui\reader\SpecReaderScreen.kt'
            Req = @('"СБОЙ"', '"ОК"', '"код %1$d"')
            Bad = @('if (entry.failed) "FAIL" else "PASS"', 'add("exit $it")')
        },
        @{
            Rel = 'MainActivity.kt'
            Req = @('Выбранное изображение превышает максимально допустимый размер.')
            Bad = @('"Selected image exceeds the maximum supported size limit."')
        },
        @{
            Rel = 'ui\PqControlViewModel.kt'
            Req = @('Голосовая диктовка пока недоступна. Введите текст вручную.', 'Свяжите PQShell для отправки решений онлайн.', 'Общая задача поставлена в офлайн-очередь', 'Входящие разбора пока не подключены в этой сборке.', 'Открыт отчёт Ежедневного обзора.')
            Bad = @('"Pair PQShell to submit decisions online.', '"Shared task queued offline (', '"Triage inbox is not wired in this build yet."', '"Opened nightly report for ', '"Opened Daily Watch report."', '"Pending owner items are ready for review')
        }
    )
    $allIssues = [Collections.Generic.List[string]]::new()
    foreach ($c in $checks) {
        $text = Expand-PqKotlinText ([IO.File]::ReadAllText((Join-Path $ktSrcRoot $c.Rel), [Text.UTF8Encoding]::new($false)))
        $issues = @(Test-RussianKotlinSlice $text $c.Rel $c.Req $c.Bad)
        foreach ($i in $issues) { $allIssues.Add($i) }
    }
    Assert-That ($allIssues.Count -eq 0) ($allIssues -join '; ')

    # Provable-failable negative fixtures for CANONR-1106 guard
    $neg1 = @(Test-RussianKotlinSlice 'const val OFFLINE_REQUIRED_LABEL = "Online connection required"' 'TriageDeckModels.kt' @('Требуется подключение к сети') @('"Online connection required"'))
    Assert-That (@($neg1 | Where-Object { $_ -match 'forbidden leaked English' }).Count -ge 1 -and @($neg1 | Where-Object { $_ -match 'missing required token' }).Count -ge 1) "CANONR-1106 negative fixture 1 failed: $($neg1 -join '; ')"

    $neg2 = @(Test-RussianKotlinSlice ('val msg = "Загрузка...' + [char]0x2014 + ' отчет"') 'ReportSectionParser.kt' @() @())
    Assert-That (@($neg2 | Where-Object { $_ -match '\.\.\.' }).Count -ge 1 -and @($neg2 | Where-Object { $_ -match 'em-dash' }).Count -ge 1 -and @($neg2 | Where-Object { $_ -match 'e-for-yo' }).Count -ge 1) "CANONR-1106 negative fixture 2 failed: $($neg2 -join '; ')"
}

$canon1104Slices = @(
    @{
        Rel = 'ui\shell\AdaptiveShellModels.kt'
        Req = @('"Главная"', '"Проекты"', '"Воркеры"', '"Лимиты"', '"Настройки"')
        Bad = @('"Home"', '"Projects"', '"Workers"', '"Limits"', '"Settings"')
    },
    @{
        Rel = 'ui\shell\PqControlShell.kt'
        Req = @('Ожидают ответа в сессиях на ПК:', 'Подключено через ', 'Подключение через ', 'Офлайн - ожидание удалённого моста PQShell.')
        Bad = @('desktop session(s) waiting for input', '"Connected via ', '"Connecting via ', 'Offline - waiting for PQShell bridge.')
    },
    @{
        Rel = 'domain\model\OfflineBannerState.kt'
        Req = @('R.string.banner_offline_cached', 'R.string.banner_offline_empty', 'R.string.banner_connecting', 'R.string.banner_queued_detail', 'R.string.banner_syncing_queue')
        Bad = @('task(s) queued offline', 'Offline - Last updated at ', 'Offline - No snapshot synced yet', '"Connecting.."', 'queued task(s)..')
    },
    @{
        Rel = 'MainActivity.kt'
        Req = @('Выбранное изображение превышает максимально допустимый размер.')
        Bad = @('Selected image exceeds the maximum supported size limit.')
    },
    @{
        Rel = 'ui\PqControlViewModel.kt'
        Req = @('R.string.session_prompt_field_label "Запрос сессии"', 'Свяжите PQShell перед запуском удалённых сборок.', 'Устройство отвязано от PQShell.', 'Голосовая задача отменена.')
        Bad = @('fieldLabel = "Session prompt"', 'Pair PQShell before starting remote builds.', 'Pair PQShell before sending steering commands.', 'Pair PQShell before launching or attaching to remote sessions.', 'Pair PQShell before running skills or scripts.', 'Pair PQShell before opening Test Lab & Stages.', 'Shared task queued offline (', 'Triage inbox is not wired in this build yet.', 'Offline - Force Kill is disabled', 'Offline - Clear Limit is disabled', 'Remote bridge manager is not configured.', 'Unpaired from PQShell.', 'Queued offline as ', 'Voice task cancelled (Undo).')
    },
    @{
        Rel = 'ui\pairing\PairingFlowDialog.kt'
        Req = @('Готово: %1$s :%2$d | Отпечаток %3$s..', 'Срок действия кода привязки истёк.')
        Bad = @('"Ready: $endpoints', 'This pairing code expired. Generate a fresh QR code in PQShell.')
    },
    @{
        Rel = 'data\bridge\PairingPayloadParser.kt'
        Req = @('URI привязки из QR пуст.', 'Отпечаток SHA-256 сертификата')
        Bad = @('Pairing QR URI is empty.', 'URI must start with ', 'Malformed query parameter', 'Port must be between 1024 and 65535.', 'Pairing code is missing.')
    },
    @{
        Rel = 'data\bridge\BridgeAuthClassifier.kt'
        Req = @('Доступ этого устройства отозван на ПК.', 'Нет разрешения в PQShell External Control.')
        Bad = @('This device is no longer enrolled', 'Device signing key changed.', 'This device was revoked on the PC.', 'Permission setup can only be changed directly on the PC.', 'Missing permission grant in PQShell External Control.')
    },
    @{
        Rel = 'data\bridge\BridgeConnectionManager.kt'
        Req = @('Несовпадение отпечатка сертификата.', 'Мост офлайн; оставлено в очереди.', 'Удалённый мост отключился.')
        Bad = @('Pairing code expired. Generate a fresh QR code', 'Endpoint host or port is invalid.', 'Failed to create Android Keystore device key:', 'Certificate fingerprint mismatch.', 'Pair PQShell before sending commands.', 'Bridge offline; kept in queue.')
    },
    @{
        Rel = 'data\bridge\EndpointSelector.kt'
        Req = @('Включён режим полёта.', 'Нет активного сетевого подключения.', 'Удалённый мост PQShell спит, выключен или недоступен.')
        Bad = @('Airplane mode is enabled.', 'No active network connection.', 'LAN-only profile is unreachable over mobile data.', 'No endpoint address is configured.', 'PQShell bridge is asleep, switched off, or unreachable.')
    },
    @{
        Rel = 'ui\home\MissionControlHomeReducer.kt'
        Req = @('Время сброса неизвестно', 'Сброс сейчас', 'Онлайн через ', 'На паузе', 'Остановлено', 'Активно', 'Готово: %1$d | На лимите: %2$d')
        Bad = @('Reset time unknown', 'Resetting now', 'Reset in ', 'Offline - Last updated at ', 'Offline - No snapshot synced yet', '"Live via ', '"Limit-Held"', '"Ready: $readyCount', 'Approvals: ${inbox.pendingApprovals}')
    },
    @{
        Rel = 'ui\home\HomeSteeringController.kt'
        Req = @('Портфолио поставлено на паузу.', 'Работа портфолио продолжена.', 'Портфолио остановлено.', 'не поддерживает удалённую остановку')
        Bad = @('Cannot pause while offline.', 'Cannot resume while offline.', 'Cannot stop while offline.', 'Portfolio paused.', 'Portfolio resumed.', 'Portfolio stopped.', 'does not support remote Stop yet.')
    },
    @{
        Rel = 'ui\home\MissionControlHomeScreen.kt'
        Req = @('"(голосовое вложение)"', 'Ожидают во входящих и на одобрении:', 'Нажмите, чтобы открыть Подписки и лимиты.')
        Bad = @('"(voice attachment)"', 'Pending inbox and approvals:', 'Tap to open Subscriptions and Limits.')
    },
    @{
        Rel = 'domain\projects\ProjectsDirectoryEngine.kt'
        Req = @('[простой]', 'Ночные ОК', 'Ночные ОШИБКА', 'Ночные УСТАР.', 'Не собрано:', 'УДЕРЖАН', 'без версии')
        Bad = @('ALL("All")', 'RUNNABLE("Runnable")', 'STALLED("Stalled")', 'UNBUILT("Unbuilt")', 'NIGHTLY_RED("Nightly Red")', '"[idle] ', '"Nightly OK"', '"Nightly RED"', '"Nightly STALE"', '"Unbuilt: ', '"unversioned"')
    },
    @{
        Rel = 'domain\projects\PrivateQueueGrouper.kt'
        Req = @('LEGACY_UNSCHEDULED_LABEL = "Без пакета"', 'numberedPackageLabel(pkg.packageNumber)')
        Bad = @('"Пакет $number"', '"Пакет ${pkg.packageNumber}"')
    },
    @{
        Rel = 'domain\projects\TicketSteeringModels.kt'
        Req = @('Закрепить', 'Удержать', 'Снять удержание', 'Запустить сейчас', 'Закреплён тикет')
        Bad = @('PIN("Pin"', 'HOLD("Hold"', 'RELEASE("Release"', 'RUN_NOW("Run Now"', 'Offline - cached queue is read-only.', 'Pinned ${command.targetLabel}.', 'Held ${command.targetLabel}.', 'Released ${command.targetLabel}.')
    },
    @{
        Rel = 'ui\projects\ProjectsAndQueueScreen.kt'
        Req = @('Готово: %1$d', 'Пакеты: %1$d | Готово к релизу: %2$d | Ожидают: %3$d', 'Пакет %1$d', 'Без пакета', 'ЗАКРЕПЛЁН', 'УДЕРЖАН')
        Bad = @('"Runnable: ${project.runnableCount}"', '"Packages: $pkgCount', 'text = "PIN"', 'text = "HELD"')
    }
)

Run-Case '11. CANONR-1104 Kotlin slice: core shell, offline banner, pairing/bridge, Home, and Projects/Queues' {
    $allIssues = [Collections.Generic.List[string]]::new()
    foreach ($c in $canon1104Slices) {
        $fullPath = Join-Path $ktSrcRoot $c.Rel
        $bytes = [IO.File]::ReadAllBytes($fullPath)
        $hasBom = ($bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF)
        if ($hasBom) { $allIssues.Add("$($c.Rel) : must be UTF-8 without BOM") }
        $text = Expand-PqKotlinText ([IO.File]::ReadAllText($fullPath, [Text.UTF8Encoding]::new($false)))
        if ($text.Contains("`r`n")) { $allIssues.Add("$($c.Rel) : must preserve LF line endings") }
        $issues = @(Test-RussianKotlinSlice $text $c.Rel $c.Req $c.Bad)
        foreach ($i in $issues) { $allIssues.Add($i) }
    }
    Assert-That ($allIssues.Count -eq 0) ($allIssues -join '; ')
}

Run-Case '12. CANONR-1104 wire protocol verbs, route keys, protocol outcomes, and PC menu invariance' {
    $wireChecks = @{
        'ui\shell\AdaptiveShellModels.kt' = @('"home"', '"projects"', '"workers"', '"limits"', '"settings"')
        'ui\home\HomeSteeringController.kt' = @('"queue pause"', '"queue resume"', '"queue stop"', '"unknown-verb"', 'Everyday Control')
        'domain\projects\TicketSteeringModels.kt' = @('"ticket pin"', '"ticket hold"', '"ticket release"', '"session launch"', '"queue list"', 'External Control')
        'data\bridge\BridgeAuthClassifier.kt' = @('"device-revoked"', '"unknown-device"', '"key-changed"', '"no-grant"', '"setup-is-local-only"', '"listening-is-off"', 'External Control')
        'data\bridge\BridgeConnectionManager.kt' = @('"voice task"', '"pairing-token-expired"', '"pairing-token-used"', '"pairing-session-missing"', 'External Control')
        'data\bridge\PairingPayloadParser.kt' = @('pqshell-pair://v1?', '"host"', '"lan"', '"port"', '"fp"', '"spki"', '"token"', '"exp"')
    }
    $allIssues = [Collections.Generic.List[string]]::new()
    foreach ($kv in $wireChecks.GetEnumerator()) {
        $text = Expand-PqKotlinText ([IO.File]::ReadAllText((Join-Path $ktSrcRoot $kv.Key), [Text.UTF8Encoding]::new($false)))
        foreach ($tok in $kv.Value) {
            if (-not $text.Contains($tok)) {
                $allIssues.Add("$($kv.Key) : lost wire/protocol token: $tok")
            }
        }
    }
    Assert-That ($allIssues.Count -eq 0) ($allIssues -join '; ')
}

Run-Case '13. provable-failable negative fixtures for CANONR-1104 Kotlin slice guard' {
    $r1 = @(Test-RussianKotlinSlice 'val h = "Offline - Last updated at $ts"' 'OfflineBannerState.kt' @('Офлайн - последнее обновление: ') @('Offline - Last updated at '))
    Assert-That (@($r1 | Where-Object { $_ -match 'forbidden leaked English' }).Count -ge 1) "CANONR-1104 negative fixture 1 did not catch English leak: $($r1 -join '; ')"

    $r2 = @(Test-RussianKotlinSlice 'val n = "Nightly OK"' 'ProjectsDirectoryEngine.kt' @('Ночные ОК') @('"Nightly OK"'))
    Assert-That (@($r2 | Where-Object { $_ -match 'forbidden leaked English' }).Count -ge 1 -and @($r2 | Where-Object { $_ -match 'missing required token' }).Count -ge 1) "CANONR-1104 negative fixture 2 did not catch English/missing token: $($r2 -join '; ')"

    $r3 = @(Test-RussianKotlinSlice "val a = `"Эта версия еще не готова...$([char]0x2014)`"" 'HomeSteeringController.kt' @() @())
    Assert-That (@($r3 | Where-Object { $_ -match 'e-for-yo' }).Count -ge 1 -and @($r3 | Where-Object { $_ -match '\.\.\.' }).Count -ge 1 -and @($r3 | Where-Object { $_ -match 'em-dash' }).Count -ge 1) "CANONR-1104 negative fixture 3 did not catch yo/style regressions: $($r3 -join '; ')"
}

$canon1107Slices = @(
    @{
        Rel = 'domain\model\InboxPacketModels.kt'
        Req = @('"Записано"', '"В очереди"', '"Отправка"', '"Отправлено"', '"Оформлен тикет"', '"В работе"', '"Повтор в очереди"')
        Bad = @('-> "Recorded"', '-> "Queued"', '-> "Sending"', '-> "Sent"', '-> "Filed as Ticket"', '-> "Running"', '-> "Retry queued"')
    },
    @{
        Rel = 'domain\voice\VoiceCaptureModels.kt'
        Req = @('AUTO(R.string.voice_language_auto "Авто", null)', 'RUSSIAN(R.string.voice_language_russian "Русский", "ru-RU")', 'UKRAINIAN(R.string.voice_language_ukrainian "Украинский", "uk-UA")', 'ENGLISH(R.string.voice_language_english "Английский", "en-US")', '"Задача"', '"Баг"', '"Хотфикс"')
        Bad = @('AUTO("Auto"', 'RUSSIAN("Russian"', 'UKRAINIAN("Ukrainian"', 'ENGLISH("English"', '"Feature"', '"Bug"', '"Hotfix"')
    },
    @{
        Rel = 'domain\voice\VoicePermissionPolicy.kt'
        Req = @('Микрофон на этом устройстве не обнаружен', 'Доступ к микрофону отключён', 'всё равно')
        Bad = @('No microphone detected on this device.', 'Microphone access is turned off.')
    },
    @{
        Rel = 'domain\voice\VoiceCaptureController.kt'
        Req = @('Не удалось начать запись:', 'Офлайн-распознавание недоступно', 'Распознавание речи на устройстве недоступно', 'Не удалось сохранить запись:', 'Голосовая задача отменена.', 'Речь ещё не распознана.')
        Bad = @('Could not start recording:', 'Offline transcription unavailable', 'On-device transcription is unavailable.', 'Failed to save recording:', 'Voice task cancelled (Undo).', 'No speech text captured yet.')
    },
    @{
        Rel = 'domain\voice\VoiceDeliveryTracker.kt'
        Req = @('Создан тикет %1$s', 'В работе: %1$s', 'Отправлено в PQShell - ожидание ID тикета..', 'Голосовая заметка в офлайн-очереди - доставится автоматически.', 'В офлайн-очереди - доставится автоматически.')
        Bad = @('Filed as $ticketDisplay', 'Running: $ticketDisplay', 'Sent to PQShell - awaiting ticket ID..', 'Voice-only note queued offline - will deliver automatically.', 'Queued offline - will deliver automatically.')
    },
    @{
        Rel = 'domain\voice\VoiceQuickEntryModels.kt'
        Req = @('"В приложении"', '"Виджет"', '"Ярлык"', '"Плитка"', 'В офлайн-очереди - доставится автоматически', 'Создан тикет %1$s (в работе)', 'Создан тикет %1$s', '"Открыть тикет"', '"Статус"', '"Статус доставки"', 'Надёжно сохранено на устройстве.')
        Bad = @('"In-App"', '"Home Widget"', '"App Shortcut"', '"Quick Settings Tile"', 'Queued offline - will deliver automatically', 'Filed as $qualified', '"Open Ticket"', '"View Status"', '"Delivery Status"', 'Saved safely on this device.')
    },
    @{
        Rel = 'data\voice\AndroidSpeechRecognizerEngine.kt'
        Req = @('распознаватель речи недоступен', 'не удалось запустить распознаватель речи', 'не удалось начать распознавание речи', 'ошибка аудиозаписи', 'сеть недоступна', 'речь не распознана', 'ошибка распознавания (код %1$d)')
        Bad = @('"speech-recognizer-unavailable"', '"speech-recognizer-init-failed"', '"speech-recognizer-start-failed"', '"audio-error"', '"network-unavailable"', '"no-speech-matched"', '"recognizer-error-$code"')
    },
    @{
        Rel = 'data\voice\AndroidM4aAudioRecorder.kt'
        Req = @('Запись не активна.', 'Отсутствует активный файл записи.')
        Bad = @('"Recorder is not active."', '"No active output file."')
    },
    @{
        Rel = 'ui\voice\VoiceCaptureSheet.kt'
        Req = @('R.string.voice_project_auto_label "авто"', 'R.string.share_size_kb "%1$d КБ"', '(голосовая заметка)')
        Bad = @('?: "auto"', ' KB)', '(voice note)')
    },
    @{
        Rel = 'ui\voice\VoiceDeliveryConfirmationChip.kt'
        Req = @('R.string.voice_project_auto_label "авто"', '(голосовая заметка)')
        Bad = @('?: "auto"', '(voice note)')
    },
    @{
        Rel = 'voice\VoiceDeliveryNotificationPoster.kt'
        Req = @('CHANNEL_ID = "pq_voice_delivery"', 'Доставка голосовых задач', 'оформлена как тикет или поставлена в офлайн-очередь.')
        Bad = @('"Voice Task Delivery"', 'Confirms when a dictated task is filed as a ticket')
    }
)

Run-Case '14. CANONR-1107 Kotlin slice: voice capture, permission policy, delivery tracking, quick entry, and UI' {
    $allIssues = [Collections.Generic.List[string]]::new()
    foreach ($c in $canon1107Slices) {
        $fullPath = Join-Path $ktSrcRoot $c.Rel
        $bytes = [IO.File]::ReadAllBytes($fullPath)
        $hasBom = ($bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF)
        if ($hasBom) { $allIssues.Add("$($c.Rel) : must be UTF-8 without BOM") }
        $text = Expand-PqKotlinText ([IO.File]::ReadAllText($fullPath, [Text.UTF8Encoding]::new($false)))
        if ($text.Contains("`r`n")) { $allIssues.Add("$($c.Rel) : must preserve LF line endings") }
        $issues = @(Test-RussianKotlinSlice $text $c.Rel $c.Req $c.Bad)
        foreach ($i in $issues) { $allIssues.Add($i) }
    }
    Assert-That ($allIssues.Count -eq 0) ($allIssues -join '; ')
}

Run-Case '15. CANONR-1107 protocol, schema, routing lexicon, resource-backed files, and ViewModel invariance' {
    $wireChecks = @{
        'domain\model\InboxPacketModels.kt' = @('SCHEMA_VERSION = 2', 'PAYLOAD_KIND_TICKET = "TICKET"', '"schemaVersion"', '"payloadKind"', '"packetId"', '"SchemaVersionUnsupported"', '"PacketIdInvalid"')
        'domain\voice\VoiceRoutingHintAnalyzer.kt' = @('draftOnly: Boolean = true', 'draftOnly = true,', 'баг|ошибк', 'помилк|зламал', 'bugs?|crash', 'релиз|релізу', 'releas(?:e|es|ed|ing)')
        'domain\voice\VoiceQuickEntryModels.kt' = @('ACTION_QUICK_VOICE_CAPTURE = "com.sza.pqcontrol.action.QUICK_VOICE_CAPTURE"', 'ACTION_OPEN_VOICE_DELIVERY = "com.sza.pqcontrol.action.OPEN_VOICE_DELIVERY"', 'SHORTCUT_ID_DICTATE_TASK = "dictate_task"', 'IN_APP("in_app"', 'WIDGET("widget"', 'SHORTCUT("shortcut"', 'QUICK_SETTINGS_TILE("tile"')
        'voice\VoiceDeliveryNotificationPoster.kt' = @('CHANNEL_ID = "pq_voice_delivery"')
        'ui\voice\InlineVoiceDictationSheet.kt' = @('R.string.voice_inline_title', 'R.string.voice_inline_insert', 'R.string.voice_inline_no_ticket_note')
        'voice\VoiceShortcutManager.kt' = @('R.string.shortcut_dictate_task_short', 'R.string.shortcut_dictate_task_long')
        'voice\VoiceTaskTileService.kt' = @('R.string.tile_voice_task_label', 'R.string.tile_voice_task_subtitle')
        'voice\VoiceTaskWidgetProvider.kt' = @('R.string.widget_voice_task_subtitle')
        'ui\PqControlViewModel.kt' = @('R.string.session_prompt_field_label "Запрос сессии"', 'Голосовая задача отменена.')
    }
    $allIssues = [Collections.Generic.List[string]]::new()
    foreach ($kv in $wireChecks.GetEnumerator()) {
        $text = Expand-PqKotlinText ([IO.File]::ReadAllText((Join-Path $ktSrcRoot $kv.Key), [Text.UTF8Encoding]::new($false)))
        foreach ($tok in $kv.Value) {
            if (-not $text.Contains($tok)) {
                $allIssues.Add("$($kv.Key) : lost invariance token: $tok")
            }
        }
    }
    Assert-That ($allIssues.Count -eq 0) ($allIssues -join '; ')
}

Run-Case '16. provable-failable negative fixtures for CANONR-1107 Kotlin slice guard' {
    $r1 = @(Test-RussianKotlinSlice 'const val OFFLINE_HEADLINE = "Queued offline - will deliver automatically"' 'VoiceQuickEntryModels.kt' @('В офлайн-очереди - доставится автоматически') @('Queued offline - will deliver automatically'))
    Assert-That (@($r1 | Where-Object { $_ -match 'forbidden leaked English' }).Count -ge 1 -and @($r1 | Where-Object { $_ -match 'missing required token' }).Count -ge 1) "CANONR-1107 negative fixture 1 did not catch English leak: $($r1 -join '; ')"

    $r2 = @(Test-RussianKotlinSlice 'CaptureDeliveryState.FILED -> "Filed as Ticket"' 'InboxPacketModels.kt' @('"Оформлен тикет"') @('-> "Filed as Ticket"'))
    Assert-That (@($r2 | Where-Object { $_ -match 'forbidden leaked English' }).Count -ge 1 -and @($r2 | Where-Object { $_ -match 'missing required token' }).Count -ge 1) "CANONR-1107 negative fixture 2 did not catch English leak: $($r2 -join '; ')"

    $r3 = @(Test-RussianKotlinSlice "val m = `"Речь еще не распознана...$([char]0x2014)`"" 'VoiceCaptureController.kt' @() @())
    Assert-That (@($r3 | Where-Object { $_ -match 'e-for-yo' }).Count -ge 1 -and @($r3 | Where-Object { $_ -match '\.\.\.' }).Count -ge 1 -and @($r3 | Where-Object { $_ -match 'em-dash' }).Count -ge 1) "CANONR-1107 negative fixture 3 did not catch yo/style regressions: $($r3 -join '; ')"
}

function Test-RussianKotlinSliceStrict([array]$Slices) {
    $allIssues = [Collections.Generic.List[string]]::new()
    foreach ($c in $Slices) {
        $fullPath = Join-Path $ktSrcRoot $c.Rel
        $bytes = [IO.File]::ReadAllBytes($fullPath)
        $hasBom = ($bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF)
        if ($hasBom) { $allIssues.Add("$($c.Rel) : must be UTF-8 without BOM") }
        $text = Expand-PqKotlinText ([IO.File]::ReadAllText($fullPath, [Text.UTF8Encoding]::new($false)))
        if ($text.Contains("`r`n")) { $allIssues.Add("$($c.Rel) : must preserve LF line endings") }
        $issues = @(Test-RussianKotlinSlice $text $c.Rel $c.Req $c.Bad)
        foreach ($i in $issues) { $allIssues.Add($i) }
    }
    return @($allIssues)
}

function Test-WholeAppRussianSweep([string]$Content, [string]$RelPath) {
    $problems = [Collections.Generic.List[string]]::new()
    if ($Content.Contains("`r`n")) { $problems.Add("$RelPath : contains CRLF line endings") }
    if ($Content.Contains('...')) { $problems.Add("$RelPath : contains forbidden ... ellipsis (use ..)") }
    if ($Content.Contains([char]0x2026)) { $problems.Add("$RelPath : contains forbidden U+2026 ellipsis (use ..)") }
    if ([regex]::IsMatch($Content, '[\u2013\u2014]')) { $problems.Add("$RelPath : contains forbidden en-dash or em-dash (use plain hyphen -)") }
    $yoHits = @([regex]::Matches($Content, $script:YoRegressionPattern) | ForEach-Object { $_.Value })
    if ($yoHits.Count -gt 0) {
        $problems.Add("$RelPath : possible e-for-yo regression: " + (($yoHits | Select-Object -Unique) -join ', '))
    }
    if ($RelPath -eq 'MainActivity.kt' -or $RelPath.StartsWith('ui\')) {
        $lines = $Content -split "`n"
        for ($i = 0; $i -lt $lines.Count; $i++) {
            $line = $lines[$i]
            if ($line -match '^\s*(//|\*|import |package )') { continue }
            if ($line -match 'Text\s*\(\s*(text\s*=\s*)?"([^"]*)"') {
                $lit = $Matches[2]
                if ($lit -match '[A-Za-z]{2,}' -and $lit -notmatch '[\u0400-\u04FF]') {
                    $problems.Add("$RelPath : line $($i + 1) leaked English Text() literal: $lit")
                }
            }
        }
    }
    return @($problems)
}

$canon1108Group1Slices = @(
    @{
        Rel = 'domain\sessions\RemoteSessionModels.kt'
        Req = @('"Однопроходной робот"', '"Прервать (Ctrl+C)"', '"Корректная остановка"', '"Вверх"', '"Вниз"', '"Влево"', '"Вправо"', 'Групповые шаблоны проектов запрещены.')
        Bad = @('"Single-pass robot"', '"Interrupt (Ctrl+C)"', '"Graceful stop"', 'Wildcard project targets are not permitted.')
    },
    @{
        Rel = 'domain\sessions\SessionLauncherAndDeckModels.kt'
        Req = @('"Спека до аудита"', '"Реализация"', '"Исправить баг"', '"Только аудит"', '"Чат по проекту"', '"Свой запрос"', '"Все активные"', '"Ждут ответа"', '"Текущий проект"', '"С завершёнными"', 'Ожидает ввода - нажмите, чтобы подключиться и ответить', 'External Control -> Device Grants', 'High-Risk Control')
        Bad = @('"Spec to Audit"', '"Audit Only"', '"Private Project Chat"', '"Custom Prompt"', '"All Active"', '"Waiting for Input"', '"Include Finished"', 'Waiting for input - tap to attach and reply', 'Open PQShell on your PC.')
    },
    @{
        Rel = 'domain\sessions\SessionLauncherController.kt'
        Req = @('fieldLabel = text.get(R.string.session_prompt_field_label "Запрос сессии")', 'Сначала откройте окно запуска сессии.', 'Просмотр на телефоне отключён.', 'PQShell Session Deck')
        Bad = @('fieldLabel = "Session prompt"', 'Open the session launcher first.', 'Detached mobile view.', 'PC bridge is offline. Reconnect to start a desktop session.')
    },
    @{
        Rel = 'domain\sessions\InteractiveSessionModels.kt'
        Req = @('Дозагрузка пропущенного вывода сессии с ПК..', 'Подключение к живой сессии на ПК..', 'Отправить прерывание Ctrl+C', 'Отправить стрелку вверх', 'Отправить стрелку вниз', 'Отправить стрелку влево', 'Отправить стрелку вправо', 'isBlocking = false')
        Bad = @('Catching up missed output from PC session..', 'Attaching to live PC session..', 'Send Tab key', 'Send Ctrl+C interrupt key', 'Send Escape key')
    },
    @{
        Rel = 'domain\sessions\InteractiveSessionController.kt'
        Req = @('fieldLabel = text.get(R.string.sessions_reply_field_label "Ответ в сессию")', 'Введите ответ перед отправкой.', 'Прерывание (Ctrl+C) отправлено', 'Запрошена корректная остановка')
        Bad = @('fieldLabel = "Session reply"', 'Enter a reply before sending.', 'Sent Interrupt (Ctrl+C) to PC session.', 'Requested graceful stop on PC session.')
    },
    @{
        Rel = 'domain\sessions\SessionOutputStreamParser.kt'
        Req = @('"Предупреждение"', '"Ошибка"', '"Да"', '"Нет"', '"Все"', '"Enter"')
        Bad = @('ifBlank { "Warning" }', 'ifBlank { "Error" }', '"$idPrefix-y", seq, timestampUtc, "Yes"', '"$idPrefix-n", seq, timestampUtc, "No"')
    },
    @{
        Rel = 'data\sessions\RemoteSessionsRepository.kt'
        Req = @('Мост вернул пустой список сессий.', 'Переподключено - часть старого вывода вытеснена на ПК', 'Состояние сессии: %1$s', 'High-Risk Control', 'Read-Only')
        Bad = @('Bridge returned an empty sessions list.', 'Reconnected - some older output was rotated on PC', 'Session state: ${newState.name', 'Could not parse session attach payload.')
    },
    @{
        Rel = 'ui\sessions\LiveDesktopSessionsScreen.kt'
        Req = @('Фильтр: %1$s', 'Ожидают ответа в сессиях на ПК: %1$d', 'sessionSyncStatusLabel(attached.syncStatus)')
        Bad = @('"Filter: ${panelState.projectFilterKey}"', 'desktop session(s) waiting for input', '"Sync: ${attached.syncStatus.name}')
    },
    @{
        Rel = 'ui\sessions\SelectiveSessionLauncherSheet.kt'
        Req = @('Проект: %1$s (%2$s) | Тикет: %3$s%4$s', '(обязательно)', '(необязательно)')
        Bad = @('"Project: ${draft.projectName}', 'Ticket: ${draft.ticketId}', '"$baseLabel (required)"', '"$baseLabel (optional)"')
    },
    @{
        Rel = 'ui\sessions\InteractiveSessionScreen.kt'
        Req = @('"Выполняется"', '"Готово"', '"Ошибка"')
        Bad = @('ToolCallStatus.RUNNING -> "Running"', 'ToolCallStatus.COMPLETED -> "Done"', 'ToolCallStatus.FAILED -> "Failed"')
    }
)

Run-Case '17. CANONR-1108 Kotlin slice: Remote Sessions & Interactive Terminal/Chat (10 files)' {
    $issues = @(Test-RussianKotlinSliceStrict $canon1108Group1Slices)
    Assert-That ($issues.Count -eq 0) ($issues -join '; ')
}

$canon1108Group2Slices = @(
    @{
        Rel = 'domain\runner\SkillScriptRunnerModels.kt'
        Req = @('"Безопасные навыки"', '"Скрипты сборки и проверок проекта"', '"Безопасный пресет"', '"Высокий риск (2x подтверждение)"', '"Заблокировано - односторонний релиз"', '"В очереди"', '"Ожидает подтверждения на ПК"', '"Выполняется"', '"Успешно"', '"Ошибка"', '"Отклонено"')
        Bad = @('"Safe Skills"', '"Project Build & Check Scripts"', '"Safe Preset"', '"High-Impact (2x Confirm)"', '"Blocked - One-Way Release"', '"Waiting for PC Confirm"', '"Succeeded"')
    },
    @{
        Rel = 'domain\runner\SkillScriptSafetyPolicy.kt'
        Req = @('validateSafeToken(text.get(R.string.runner_field_project "Проект")', 'validateSafeToken(text.get(R.string.runner_field_ticket "Тикет")', 'одностороннего релиза', 'одно из значений', '"one-way-release-forbidden"', '"raw-shell-forbidden"', '"double-confirmation-wrong-target"')
        Bad = @('validateSafeToken("Project"', 'validateSafeToken("Ticket"', 'cannot be a wildcard.', 'must be a valid integer.')
    },
    @{
        Rel = 'domain\runner\SkillScriptRunnerController.kt'
        Req = @('Офлайн - каталог доступен только для чтения.', 'Загружено навыков:', 'Запуск навыка высокого риска', 'Запуск скрипта высокого риска', '"параметры по умолчанию"')
        Bad = @('Offline - catalog is read-only.', 'Run High-Impact Skill', 'Run High-Impact Script', '"default parameters"')
    },
    @{
        Rel = 'data\runner\SkillScriptRunnerRepository.kt'
        Req = @('Не удалось разобрать ответ каталога навыков.', 'Не удалось разобрать ответ каталога скриптов.', '"Навык"', '"Скрипт"', 'Ожидание подтверждения на ПК.', 'High-Risk Control')
        Bad = @('Could not parse skills catalog response.', 'Could not parse scripts catalog response.', '"Script Preset"', 'Waiting for confirmation on your PC.')
    },
    @{
        Rel = 'ui\runner\GuidedSkillScriptRunnerScreen.kt'
        Req = @('Проект: %1$s', '"Включено (true)"', '"Отключено (false)"', '"Введите целое число.."', '"портфолио"', 'Параметры: %1$s', '| код %1$d')
        Bad = @('"Project: ${item.projectKey}"', '"Enabled (true)"', '"Disabled (false)"', '"Enter integer.."', 'ifBlank { "portfolio" }', '"Parameters: ${step.parameterSummary}"', '| exit $it')
    }
)

Run-Case '18. CANONR-1108 Kotlin slice: Guided Skill & Script Runner (5 files)' {
    $issues = @(Test-RussianKotlinSliceStrict $canon1108Group2Slices)
    Assert-That ($issues.Count -eq 0) ($issues -join '; ')
}

$canon1108Group3And4Slices = @(
    @{
        Rel = 'domain\lab\TestLabModels.kt'
        Req = @('Личные устройства никогда не очищаются', '"Windows-стенд"', '"Android-устройство"', '"Эмулятор"', '"Профиль браузера"', 'Сохранён на диск для освобождения памяти ПК.', 'Групповые шаблоны целей лаборатории запрещены.', 'External Control -> Device Grants', 'High-Risk Control', 'Everyday Control')
        Bad = @('Personal devices are never wiped', '"Windows Stage"', '"Android Device"', '"Browser Profile"', 'Saved to disk to free PC memory.', 'Wildcard lab targets are not permitted.')
    },
    @{
        Rel = 'data\lab\TestLabWireDtos.kt'
        Req = @('Удержание владельца включено для', 'Стенд %1$s усыплён - освобождено %2$d МБ памяти ПК.', 'память ПК освобождена', 'защищённое окно', '"Сборка"', '"Эмулятор"', '"Стенд"')
        Bad = @('Owner Hold enabled on', 'PC memory reclaimed', 'Bridge returned invalid screenshot payload.', 'showing a secure window.', '"build" -> "Build"')
    },
    @{
        Rel = 'data\lab\TestLabRepository.kt'
        Req = @('Мост вернул пустой снимок лаборатории.', 'не поддерживает захват скриншотов.', 'Разбудите его явно перед захватом скриншота.')
        Bad = @('Bridge returned an empty lab snapshot.', 'does not support screenshot capture.', 'Wake it explicitly before capturing a screenshot.')
    },
    @{
        Rel = 'domain\lab\TestLabController.kt'
        Req = @('Офлайн - показаны кэшированные цели лаборатории только для чтения.', 'изменить удержание владельца', 'защищённое окно', 'Офлайн - переподключитесь к PQShell, чтобы')
        Bad = @('Offline - showing cached test lab targets read-only.', '"toggle Owner Hold"', 'Screen capture blocked because', 'Offline - reconnect to PQShell to ')
    },
    @{
        Rel = 'ui\lab\TestLabAndStageViewerScreen.kt'
        Req = @('(устар.: %2$d)', '"Удержание владельца"', '"Удержание: %1$s"', '"УСТАР."', '"ОС %1$s"', 'Статус %1$s: %2$s')
        Bad = @('stale)"', 'add("Owner Hold")', 'add("Held $duration")', 'add("STALE")', 'add("OS ${target.osVersion}")', 'status: $label')
    },
    @{
        Rel = 'data\bridge\TlsPinValidator.kt'
        Req = @('Отпечаток сертификата не настроен.', 'Отпечаток сертификата сервера не совпадает', 'TLSv1.3', 'TLSv1.2', 'SPKI', 'X.509')
        Bad = @('No certificate pin configured.', 'Server certificate fingerprint does not match', 'Server presented no TLS certificate.', 'Neither TLSv1.3 nor TLSv1.2 is supported on this device.')
    },
    @{
        Rel = 'data\bridge\DirectTlsBridgeTransport.kt'
        Req = @('Сервер закрыл TLS-соединение без ответа.')
        Bad = @('Server closed TLS connection without replying.')
    }
)

Run-Case '19. CANONR-1108 Kotlin slice: Mobile Test Lab & Stage Viewer plus TLS error sources' {
    $issues = @(Test-RussianKotlinSliceStrict $canon1108Group3And4Slices)
    $viewerText = [IO.File]::ReadAllText((Join-Path $ktSrcRoot 'ui\lab\StageScreenshotViewerSheet.kt'), [Text.UTF8Encoding]::new($false))
    if ($viewerText -match 'Text\s*\(\s*(text\s*=\s*)?"[A-Za-z]{2,}') {
        $issues += 'ui\lab\StageScreenshotViewerSheet.kt : leaked hardcoded English Text() literal'
    }
    Assert-That ($issues.Count -eq 0) ($issues -join '; ')
}

Run-Case '20. CANONR-1108 protocol/safety invariance and whole-app Russian UI regression sweep' {
    $wireChecks = @{
        'domain\sessions\RemoteSessionModels.kt' = @('"claude"', '"codex"', '"gemini"', '"antigravity"', '"single-pass-robot"', '"interrupt"', '"graceful"', '"tab"', '"ctrl-c"', '"esc"', '"up"', '"down"', '"left"', '"right"', '"enter"', 'canSelfWiden: Boolean = false')
        'domain\sessions\SessionLauncherAndDeckModels.kt' = @('"spec-to-audit"', '"implement"', '"fix-bug"', '"audit"', '"private-chat"', '"custom"', 'External Control -> Device Grants', 'desktopSessionsPreserved = true')
        'data\sessions\RemoteSessionsRepository.kt' = @('"sessions list"', '"session launch"', '"session attach"', '"session input"', '"session stop"', '"terminal.output"', '"terminal.state"', '"terminal.snapshot"', '"terminal.resized"', 'desktopSessionPreserved = true')
        'domain\runner\SkillScriptRunnerModels.kt' = @('"skills list"', '"scripts list"', '"skill run"', '"script run"', 'canSelfWiden = false')
        'domain\runner\SkillScriptSafetyPolicy.kt' = @('FORBIDDEN_RELEASE_REGEX', 'RAW_SHELL_ARG_KEYS', 'SHELL_INTERPRETER_NAMES', 'CONFIRMATION_MIN_GAP_MS = 1_000L', '"one-way-release-forbidden"', '"raw-shell-forbidden"', '"double-confirmation-wrong-target"')
        'domain\lab\TestLabModels.kt' = @('NO_AUTO_WAKE_ON_REFRESH = true', 'canSelfWiden: Boolean = false', 'External Control -> Device Grants')
        'data\lab\TestLabRepository.kt' = @('"lab list"', '"lab hold"', '"stage wake"', '"stage sleep"', '"screenshot capture"', 'if (target.state.isSleeping)')
    }
    $allIssues = [Collections.Generic.List[string]]::new()
    foreach ($kv in $wireChecks.GetEnumerator()) {
        $text = Expand-PqKotlinText ([IO.File]::ReadAllText((Join-Path $ktSrcRoot $kv.Key), [Text.UTF8Encoding]::new($false)))
        foreach ($tok in $kv.Value) {
            if (-not $text.Contains($tok)) {
                $allIssues.Add("$($kv.Key) : lost invariance token: $tok")
            }
        }
    }

    # Whole-app sweep across every Kotlin source file under app/src/main/java/com/sza/pqcontrol/
    $allKtFiles = @(Get-ChildItem -LiteralPath $ktSrcRoot -Recurse -Filter '*.kt' | Sort-Object FullName)
    Assert-That ($allKtFiles.Count -ge 100) "expected >= 100 Kotlin source files, got $($allKtFiles.Count)"
    $prefixLen = $ktSrcRoot.Length + 1
    foreach ($f in $allKtFiles) {
        $rel = $f.FullName.Substring($prefixLen)
        $bytes = [IO.File]::ReadAllBytes($f.FullName)
        if ($bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF) {
            $allIssues.Add("$rel : must be UTF-8 without BOM")
        }
        $content = [IO.File]::ReadAllText($f.FullName, [Text.UTF8Encoding]::new($false))
        foreach ($p in @(Test-WholeAppRussianSweep $content $rel)) {
            $allIssues.Add($p)
        }
    }
    Assert-That ($allIssues.Count -eq 0) ($allIssues -join '; ')
}

Run-Case '21. provable-failable negative fixtures for CANONR-1108 slices and whole-app sweep guard' {
    $r1 = @(Test-RussianKotlinSlice 'val s = "Waiting for input - tap to attach and reply"' 'SessionLauncherAndDeckModels.kt' @('Ожидает ввода - нажмите, чтобы подключиться и ответить') @('Waiting for input - tap to attach and reply'))
    Assert-That (@($r1 | Where-Object { $_ -match 'forbidden leaked English' }).Count -ge 1 -and @($r1 | Where-Object { $_ -match 'missing required token' }).Count -ge 1) "CANONR-1108 negative fixture 1 failed: $($r1 -join '; ')"

    $r2 = @(Test-RussianKotlinSlice 'val p = "Owner Hold enabled on STAGING"' 'TestLabWireDtos.kt' @('Удержание владельца включено для') @('Owner Hold enabled on'))
    Assert-That (@($r2 | Where-Object { $_ -match 'forbidden leaked English' }).Count -ge 1 -and @($r2 | Where-Object { $_ -match 'missing required token' }).Count -ge 1) "CANONR-1108 negative fixture 2 failed: $($r2 -join '; ')"

    $r3 = @(Test-WholeAppRussianSweep "Text(`"Click here...`")`nval x = `"еще отчет`"" 'ui\fake\FakeScreen.kt')
    Assert-That (@($r3 | Where-Object { $_ -match 'leaked English Text\(\)' }).Count -ge 1 -and @($r3 | Where-Object { $_ -match '\.\.\.' }).Count -ge 1 -and @($r3 | Where-Object { $_ -match 'e-for-yo' }).Count -ge 1) "CANONR-1108 negative fixture 3 failed: $($r3 -join '; ')"
}

$clock.Stop()
Write-Host ("pqshell-android-russian-ui: {0} case(s), {1} passed, {2} failed, {3:N2} s" -f $run, $passed, $failed, $clock.Elapsed.TotalSeconds)
exit $(if ($failed -gt 0) { 1 } else { 0 })
