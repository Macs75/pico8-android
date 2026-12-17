extends Node

enum ExecutionMode {PICO8, TELNETSSH}
@export var execution_mode: ExecutionMode = ExecutionMode.PICO8
@export var debug_cart_path: String = ""

var pico_pid = null

# Async Restart State Machine
enum RestartState {IDLE, REQUESTED, SENDING_CTRL_DOWN, SENDING_Q_DOWN, SENDING_Q_UP, SENDING_CTRL_UP, WAITING_FOR_EXIT, LAUNCHING}
var restart_state: RestartState = RestartState.IDLE
var pending_restart_path: String = ""
var state_timer: int = 0
var process_check_timer: int = 0
var last_received_data = ""
var last_received_time = 0

var is_intent_session: bool = false
signal intent_session_started

# Process suspension state
var is_process_suspended: bool = false

# URL Handler Thread
var _url_thread: Thread
var _url_thread_active: bool = false
var _xdg_url_connection_allowed: bool = false
var PIPE_XDG = PicoBootManager.APPDATA_FOLDER + "/package/tmp/xdgopen"

func _ready() -> void:
	if Engine.is_embedded_in_editor():
		return
	# Connect to Applinks for runtime updates (hot swap)
	if Applinks:
		if not Applinks.data_received.is_connected(_on_applinks_data_received):
			Applinks.data_received.connect(_on_applinks_data_received)
		
	# FIX PERMISSIONS
	var pkg_path = PicoBootManager.APPDATA_FOLDER + "/package"
	var busybox_path = pkg_path + "/busybox"
	var script_path = pkg_path + "/start_pico_proot.sh"
	
	print("Applying permissions to: " + pkg_path)
	OS.execute(PicoBootManager.BIN_PATH + "/sh", ["-c", "chmod 755 " + busybox_path + " " + script_path])
	
	match execution_mode:
		ExecutionMode.PICO8:
			# Check if we have an initial intention (cold boot)
			var initial_path = await _get_target_path()
			_launch_pico8(initial_path)
		
		ExecutionMode.TELNETSSH:
			var cmdline = 'cd ' + pkg_path + '; ln -s busybox ash; LD_LIBRARY_PATH=. ./busybox telnetd -l ./ash -F -p 2323'
			pico_pid = OS.create_process(
				PicoBootManager.BIN_PATH + "/sh",
				["-c", cmdline]
			)
			print("executing as pid " + str(pico_pid) + "\n" + cmdline)
	
	if Applinks:
		_url_thread = Thread.new()
		_url_thread_active = true
		_url_thread.start(_url_pipe_thread_function)

	if OS.is_debug_build() and execution_mode == ExecutionMode.TELNETSSH:
		OS.create_process(
			PicoBootManager.BIN_PATH + "/sh",
			["-c", 'cd ' + PicoBootManager.APPDATA_FOLDER + '/package; ln -s busybox ash; LD_LIBRARY_PATH=. ./busybox telnetd -l ./ash -F -p 2323']
		)

func restart_pico8() -> void:
	if restart_state != RestartState.IDLE:
		print("Restart already via generic input in progress.")
		return

	print("Restarting PICO-8 (Triggering State Machine)...")
	pending_restart_path = "" # Empty path means reload default/Splore
	restart_state = RestartState.REQUESTED

func _on_applinks_data_received(data: String) -> void:
	print("Runtime AppLink received: ", data)
	
	is_intent_session = true # Mark session as controlled by external launcher
	intent_session_started.emit()
	
	if data.is_empty():
		return

	# Block re-entry if we are already in the middle of a restart logic
	if restart_state != RestartState.IDLE:
		print("Restart already in progress (State: ", restart_state, "). Ignoring concurrent intent.")
		return

	# Debounce: Ignore duplicate intents arriving 
	var current_time = Time.get_ticks_msec()
	if data == last_received_data:
		print("Ignoring duplicate/redundant intent data.")
		return
		
	last_received_data = data
	last_received_time = current_time

	# Decode the new data using our robust logic
	# Start the Async Restart Sequence
	pending_restart_path = await _decode_and_fix_path(data)
	restart_state = RestartState.REQUESTED
	print("Restart Sequence Initiated for: ", pending_restart_path)

func _launch_pico8(target_path: String) -> void:
	# Ensure clean slate (in case force kill was needed or cold boot)
	if pico_pid:
		_kill_all_pico_processes()
		pico_pid = null
	
	# Reset suspension state
	is_process_suspended = false
	
	var pkg_path = PicoBootManager.APPDATA_FOLDER + "/package"
	var env_setup = "export HOME=" + pkg_path + "; "
	var start_with_splore = PicoBootManager.get_setting("settings", "start_with_splore", true)
	var run_arg = " -splore" if start_with_splore else ""
	var extra_bind_export = ""
	var root_bind_export = ""
	var bbs_bind_export = ""


	if target_path.is_empty():
		# Root path is meaningful for both splore (browses this dir) and command
		# prompt (typing `splore` uses this dir), so always set it.
		run_arg += " -root_path /home/public/data/carts"
	else:
		var fname_lower = target_path.get_file().to_lower()
		if fname_lower == "splore.p8" or fname_lower == "splore.p8.png":
			# Special "user asked for splore" filename — force splore regardless of setting.
			run_arg = " -splore"
		elif target_path.begins_with(PicoBootManager.PUBLIC_FOLDER):
			run_arg = " -run " + target_path.replace(PicoBootManager.PUBLIC_FOLDER, "/home/public")
		else:
			# External path: bind the parent directory to /home/custom_mount
			# properly escape single quotes for shell context: ' becomes '\''
			var parent_dir = target_path.get_base_dir().replace("'", "'\\''")
			
			# VALIDATE PATH EXISTENCE
			# Android External Storage paths often arrive valid but unreadable if permissions are missing
			# Or if they are symbolic links (like /Roms/) that apps can't see.
			var dir_access = DirAccess.open(parent_dir)
			if not dir_access:
				print("ERROR: Cannot access external bind directory: ", parent_dir)
				print("Attempting to proceed, but bind will likely fail.")
				# Fallback? No, we can't guess where the file is if the path is wrong.
			else:
				print("External bind directory validated: ", parent_dir)
			
			var filename = _escape_filename_for_shell(target_path.get_file())
			# We will construct extra_bind_export later to allow multiple binds
			extra_bind_export = "--bind=" + parent_dir + ":/home/custom_mount"
			run_arg = " -run /home/custom_mount/" + filename
	
		# --- Custom Root Path Logic ---
		var config = ConfigFile.new()
		var err = config.load("user://settings.cfg")
		if err == OK:
			var custom_root = config.get_value("settings", "custom_root_path", "")
			if not custom_root.is_empty():
				# Robustness: Sanitize just in case config has raw URI
				var clean_root = PicoBootManager.sanitize_uri(custom_root)
				
				var root_access = DirAccess.open(clean_root)
				if root_access:
					print("Applying custom root path: ", clean_root)
					var base_name = fname_lower.get_basename()

					# to support offline multicarts: default is to use /bbs/carts else if the name is numeric we bind the relative path from pico8 folder
					# this may break in the future if the bbs folder structure changes
					var subfolder = "carts"
					if base_name.is_valid_int():
						if base_name.length() >= 5:
							subfolder = base_name[0]
						else:
							subfolder = "0"
						
					var folder_name = clean_root.trim_suffix("/").get_file()
					root_bind_export = "export PROOT_ROOT_BIND='--bind=" + clean_root.replace("'", "'\\''") + ":/home/custom_mount/" + folder_name + "'; "
					bbs_bind_export = "export PROOT_BBS_BIND='--bind=" + clean_root.replace("'", "'\\''") + ":/home/public/data/bbs/" + subfolder + "'; "
					
					# 2. Add -root_path arg to PICO-8
					run_arg += " -root_path /home/custom_mount/" + folder_name
				else:
					print("Custom root path invalid or inaccessible: ", clean_root, " (Raw: ", custom_root, ")")
			else:
				run_arg += " -root_path /home/public/data/carts"

	# Finalize export string
	if not extra_bind_export.is_empty():
		extra_bind_export = "export PROOT_EXTRA_BIND='" + extra_bind_export + "'; "
	
	# 3. Synchronize and Recreate Pipes (Force Clean State)
	# We perform this ON EVERY LAUNCH to prevent stale regular files or broken permissions
	if PicoVideoStreamer.instance:
		# 1. PAUSE Godot connection attempts entirely
		PicoVideoStreamer.instance.hold_connection()
		_xdg_url_connection_allowed = false
		print("URL Handler: Suspended connection attempts.")
		
		# Move the old pipes aside: a thread blocked on them stays blocked on the same
		# FIFO, and the pokes below can never hit the new pipes created in step 4.
		OS.execute(PicoBootManager.BIN_PATH + "/sh", ["-c", "cd " + pkg_path + "/tmp && " + \
			"for p in pico8.vid pico8.in xdgopen; do [ -e $p ] && mv -f $p $p.old; done"])
		
		# 2. POKE pipes to unblock any background threads that might be stuck in JNI pipe_open().
		# IMPORTANT: We guard with 'test -p' to ONLY write to existing FIFOs.
		# Without the guard, '>' would create a *regular file* if the FIFO doesn't exist yet,
		# which would then cause the subsequent 'mkfifo' command to fail.
		print("URL Handler: Sending asynchronous 'poke' signals to unblock pipes...")
		var poke_cmd = "cd " + pkg_path + "; " + \
					  "(test -p tmp/pico8.vid.old && timeout 0.2s sh -c 'echo poke > tmp/pico8.vid.old' || true) & " + \
					  "(test -p tmp/pico8.in.old && timeout 0.2s sh -c 'cat tmp/pico8.in.old > /dev/null' || true) & " + \
					  "(test -p tmp/xdgopen.old && timeout 0.2s sh -c 'echo poke > tmp/xdgopen.old' || true) &"
		OS.create_process(PicoBootManager.BIN_PATH + "/sh", ["-c", poke_cmd])

		# 3. Sync Wait (Ensure thread has actually stopped/closed)
		print("Waiting for Video Streamer to release pipes...")
		var wait_start = Time.get_ticks_msec()
		while not PicoVideoStreamer.instance.is_pipe_reset_complete():
			await get_tree().process_frame
			if (Time.get_ticks_msec() - wait_start) > 2000:
				print("Pipe Release Timeout! Proceeding anyway...")
				break
		print("Pipes released by Godot.")

	print("Recreating pipes from Godot...")
	# Use system mkfifo (/system/bin/mkfifo -> toybox). The bundled busybox mkfifo
	# returns exit code 1 on this device, causing all pipes to fail to be created.
	var mkfifo_cmd = "cd " + pkg_path + "; " + \
					 "mkdir -p tmp; " + \
					 "rm -f tmp/pico8.vid tmp/pico8.in tmp/xdgopen; " + \
					 "mkfifo tmp/pico8.vid tmp/pico8.in tmp/xdgopen; " + \
					 "chmod 666 tmp/pico8.vid tmp/pico8.in tmp/xdgopen"
	var pipe_res = []
	var pipe_err = OS.execute(PicoBootManager.BIN_PATH + "/sh", ["-c", mkfifo_cmd], pipe_res)
	print("Pipe recreation finished with exit code %d. Output: %s" % [pipe_err, pipe_res])
	
	# 4. Resume Godot connection attempts
	if PicoVideoStreamer.instance:
		print("Resuming Godot connection attempts...")
		PicoVideoStreamer.instance.allow_connection()
	
	_xdg_url_connection_allowed = true
	print("URL Handler: Resumed connection attempts.")

	var cmdline = env_setup + extra_bind_export + root_bind_export + bbs_bind_export + 'cd ' + pkg_path + '; LD_LIBRARY_PATH=. ./busybox ash start_pico_proot.sh' + run_arg + ' >' + PicoBootManager.PUBLIC_FOLDER + '/logs/pico_out.txt 2>' + PicoBootManager.PUBLIC_FOLDER + "/logs/pico_err.txt"
	
	pico_pid = OS.create_process(
		PicoBootManager.BIN_PATH + "/sh",
		["-c", cmdline]
	)
	print("executing as pid " + str(pico_pid) + "\n" + cmdline)


func _escape_filename_for_shell(path: String) -> String:
	# Escapes dangerous shell characters by prepending backslash for unquoted context
	# Backslash MUST be replaced first to avoid double escaping
	var res = path.replace("\\", "\\\\")
	
	var chars = [";", "&", "|", "$", "\"", "'", "(", ")", "<", ">", "`", " "]
	for c in chars:
		res = res.replace(c, "\\" + c)
	return res

func _download_file(url: String) -> String:
	print("Attempting to download: ", url)
	var http_request = HTTPRequest.new()
	add_child(http_request)
	
	var filename = url.get_file()
	if filename.is_empty() or not "." in filename:
		filename = "downloaded_cart.p8.png" # Fallback name
	
	# Decode URL encoding in filename just in case
	filename = filename.uri_decode()
	
	var target_dir = PicoBootManager.PUBLIC_FOLDER + "/data/carts"
	var target_path = target_dir + "/" + filename
	
	# Ensure directory exists
	DirAccess.make_dir_recursive_absolute(target_dir)

	http_request.download_file = target_path
	var error = http_request.request(url)
	if error != OK:
		print("An error occurred in the HTTP request.")
		http_request.queue_free()
		return ""
	
	var result = await http_request.request_completed
	# result is [result, response_code, headers, body]
	var response_code = result[1]
	
	http_request.queue_free()
	
	if response_code != 200:
		print("Download failed with response code: ", response_code)
		return ""
		
	print("Download successful: ", target_path)
	return target_path

func _decode_and_fix_path(uri: String) -> String:
	# Attempt to unwrap content:// URIs that cloak file:// paths
	# (e.g. content://com.android.providers.media.../file%3A%2F%2F...)	
	# if it starts with "/" already decoded by the intent plugin, no need to redo
	if not uri.begins_with("/"):
		var decoded_path = uri.uri_decode()
			
		# triple encoded
		if "file%3A" in decoded_path or "http%3A" in decoded_path or "http%3A" in decoded_path:
			decoded_path = decoded_path.uri_decode()

		decoded_path = decoded_path.uri_decode()
		print("Decoded URI: ", decoded_path)

		# Handle HTTP/HTTPS URLs asynchronously
		if decoded_path.begins_with("http://") or decoded_path.begins_with("https://"):
			return await _download_file(decoded_path)

		var file_prefix = "file://"
		var search_idx = decoded_path.find(file_prefix)
		if search_idx != -1:
			uri = decoded_path.substr(search_idx + file_prefix.length())
	
	print("Final Target Path: ", uri)
	return uri

func _get_target_path() -> String:
	var uri = ""
	if Applinks:
		var data = Applinks.get_data()
		if not data.is_empty():
			uri = data
			is_intent_session = true # Mark session as controlled by external launcher
			intent_session_started.emit()
			# The activity keeps returning its launch intent on every resume:
			# mark it as handled so it isn't taken for a new request (#88)
			Applinks.last_data = data
			last_received_data = data
		print("AppLinks returned: ", uri)

	if not uri.is_empty():
		return await _decode_and_fix_path(uri)

	# 2. Fallback to Editor Debug Property
	return debug_cart_path

func _kill_all_pico_processes() -> void:
	# Build a kill command that targets all related processes safely
	# Use both pkill (pattern) and killall (exact name) for maximum coverage
	var kill_cmd = "pkill -9 -f start_pico_proot.sh; " + \
				   "pkill -9 -f proot; killall -9 proot; " + \
				   "pkill -9 -f qemu; killall -9 qemu-i386-static; " + \
				   "pkill -9 -f pico8_64; killall -9 pico8_64; " + \
				   "pkill -9 -f pulseaudio; killall -9 pulseaudio; "
				   # Note: Avoid 'pkill -f pico8' as it hits the java app io.wip.pico8
	
	OS.execute(PicoBootManager.BIN_PATH + "/sh", ["-c", kill_cmd], [])
	print("Executed cleanup kill command: " + kill_cmd)

func _process(_delta: float) -> void:
	match restart_state:
		RestartState.IDLE:
			# Normal monitoring - Throttled to 1s
			if Time.get_ticks_msec() > process_check_timer:
				process_check_timer = Time.get_ticks_msec() + 1000
				if pico_pid and not OS.is_process_running(pico_pid):
					print("PICO-8 Process died! (PID: " + str(pico_pid) + ")")
					pico_pid = null
					if PicoVideoStreamer.instance and not PicoVideoStreamer.instance.has_pico_started():
						_show_start_failure()
					else:
						get_tree().quit()
				
		RestartState.REQUESTED:
			# Step 1: Send Ctrl Down
			if PicoVideoStreamer.instance:
				print("Sending Graceful Quit (Ctrl+Q) Sequence...")
				PicoVideoStreamer.instance.block_reconnect()
				# Key 224 (Ctrl), Down=True
				PicoVideoStreamer.instance.send_key(224, true, false, 0) # No mod needed for mod key itself
				restart_state = RestartState.SENDING_CTRL_DOWN
				state_timer = Time.get_ticks_msec()
			else:
				print("Skipping graceful quit.")
				restart_state = RestartState.WAITING_FOR_EXIT
				state_timer = Time.get_ticks_msec() - 5000 # Skip wait
		
		RestartState.SENDING_CTRL_DOWN:
			# Step 2: Wait 50ms, then Q Down
			if (Time.get_ticks_msec() - state_timer) > 50:
				if PicoVideoStreamer.instance:
					# Key 20 (Q), Down=True, Mod=64 (Ctrl)
					PicoVideoStreamer.instance.send_key(20, true, false, 64)
				restart_state = RestartState.SENDING_Q_DOWN
				state_timer = Time.get_ticks_msec()

		RestartState.SENDING_Q_DOWN:
			# Step 3: Wait 100ms, then Q Up
			if (Time.get_ticks_msec() - state_timer) > 100:
				if PicoVideoStreamer.instance:
					PicoVideoStreamer.instance.send_key(20, false, false, 64)
				restart_state = RestartState.SENDING_Q_UP
				state_timer = Time.get_ticks_msec()

		RestartState.SENDING_Q_UP:
			# Step 4: Wait 50ms, then Ctrl Up
			if (Time.get_ticks_msec() - state_timer) > 50:
				if PicoVideoStreamer.instance:
					PicoVideoStreamer.instance.send_key(224, false, false, 0)
				restart_state = RestartState.WAITING_FOR_EXIT
				state_timer = Time.get_ticks_msec()

		RestartState.WAITING_FOR_EXIT:
			# Step 5: Wait for process to die
			if not pico_pid or not OS.is_process_running(pico_pid):
				print("Process quit gracefully!")
				_complete_restart()
			elif (Time.get_ticks_msec() - state_timer) > 3000:
				print("Graceful quit timed out. Proceeding anyway.")
				# _kill_all_pico_processes() # Disabled per user request
				_complete_restart()

# PICO-8 died before sending any picture: explain it instead of just closing.
func _show_start_failure() -> void:
	# Without its version file the package is unpacked again on the next start
	DirAccess.remove_absolute("user://package/package_version")
	UIUtils.create_message_dialog(get_tree().root, "PICO-8 could not start",
		"PICO-8 could not start.\n\nClose the app and open it again: its files will be unpacked once more.\n\nIf this keeps happening, check the files in Documents/pico8/logs.",
		"CLOSE", get_tree().quit)

func _complete_restart() -> void:
	restart_state = RestartState.LAUNCHING
	
	# Force cleanup of any lingering processes (even if graceful quit worked, clean up zombies)
	_kill_all_pico_processes()
	pico_pid = null

	# Cleanup temp files that might block restart (PID files, sockets)
	# The FIFOs are kept: _launch_pico8 needs them to unblock waiting threads, then recreates them
	var pkg_path = PicoBootManager.APPDATA_FOLDER + "/package"
	var rm_cmd = "rm -rf " + pkg_path + "/ptmp/*; " + \
				 "find " + pkg_path + "/tmp/ -mindepth 1 -not -name 'xdgopen' -not -name 'pico8.vid' -not -name 'pico8.in' -exec rm -rf {} +"
	OS.execute(PicoBootManager.BIN_PATH + "/sh", ["-c", rm_cmd], [])

	# Final Step: Launch new process
	print("Launching new PICO-8 instance: ", pending_restart_path)
	await _launch_pico8(pending_restart_path)
	restart_state = RestartState.IDLE

func _notification(what: int) -> void:
	match what:
		NOTIFICATION_APPLICATION_FOCUS_OUT:
			suspend_pico_process()
		NOTIFICATION_APPLICATION_FOCUS_IN:
			resume_pico_process()

func _exit_tree() -> void:
	print("RunCmd: _exit_tree start")
	_url_thread_active = false
	if _url_thread and _url_thread.is_started():
		print("RunCmd: Leaving url thread running (bypassing wait_to_finish to prevent Godot deadlock).")
	else:
		print("RunCmd: No active url thread.")

func _url_pipe_thread_function() -> void:
	print("URL Handler: Thread started")
	while _url_thread_active:
		if not _xdg_url_connection_allowed:
			OS.delay_msec(200)
			continue
			
		# print("URL Handler: Waiting for writer on ", PIPE_XDG, "...")
		var pipe_id = Applinks.pipe_open(PIPE_XDG, 0) # Mode 0 = READ
		if pipe_id != -1:
			print("URL Handler: Writer connected!")
			# pipe_read blocks until at least 1 byte is available or writer closes
			var data = Applinks.pipe_read(pipe_id, 1024)
			if data.size() > 0:
				var url = data.get_string_from_utf8().strip_edges()
				if url == "quit-daemon":
					print("URL Handler: Received quit signal")
					Applinks.pipe_close(pipe_id)
					continue # Check _url_thread_active
				
				if url.begins_with("http"):
					print("URL Handler: Opening URL: ", url)
					OS.shell_open.call_deferred(url)
				else:
					print("URL Handler: Received non-URL data: ", url)
			
			Applinks.pipe_close(pipe_id)
		else:
			# Open failed (not found or already opened?)
			print("URL Handler: Failed to open ", PIPE_XDG, " - Retrying in 500ms")
			OS.delay_msec(500)

func suspend_pico_process() -> void:
	# Only suspend if we have a valid PID (meaning PICO-8 should be running)
	if not pico_pid or pico_pid <= 0 or is_process_suspended:
		return
	
	if not OS.is_process_running(pico_pid):
		return
	
	# Notify video streamer to pause timeout monitoring
	if PicoVideoStreamer.instance:
		PicoVideoStreamer.instance.is_pico_suspended = true
	
	# Suspend proot and pico8_64
	# Note: NOT suspending pulseaudio to avoid audio state issues on resume
	var suspend_cmd = "pkill -STOP proot; pkill -STOP pico8_64"
	var result = OS.execute(
		PicoBootManager.BIN_PATH + "/sh",
		["-c", suspend_cmd],
		[],
		false
	)
	
	if result == OK:
		is_process_suspended = true
		print("PICO-8 process tree suspended")
	else:
		print("Failed to suspend PICO-8 process tree")

func resume_pico_process() -> void:
	# Only resume if we have a valid PID and process is currently suspended
	if not pico_pid or pico_pid <= 0 or not is_process_suspended:
		return
	
	if not OS.is_process_running(pico_pid):
		is_process_suspended = false
		return
	
	# Notify video streamer to resume timeout monitoring
	if PicoVideoStreamer.instance:
		PicoVideoStreamer.instance.is_pico_suspended = false
		# Reset the timeout timer so we don't get false timeout immediately
		PicoVideoStreamer.instance.last_message_time = Time.get_ticks_msec()
	
	# Resume proot and pico8_64
	# Note: NOT resuming pulseaudio since we didn't suspend it
	var resume_cmd = "pkill -CONT proot; pkill -CONT pico8_64"
	var result = OS.execute(
		PicoBootManager.BIN_PATH + "/sh",
		["-c", resume_cmd],
		[],
		false
	)
	
	if result == OK:
		is_process_suspended = false
		print("PICO-8 process tree resumed")
	else:
		print("Failed to resume PICO-8 process tree")
