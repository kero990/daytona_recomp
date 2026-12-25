set pagination off
set confirm off
break hle_input_key
commands
silent
printf "KEYDOWN down=%d vk=0x%02X scan=0x%02X focus=0x%X\n", down, vk, scan, hle_focus_window()
continue
end
break q_push
commands
silent
printf "QPUSH hwnd=0x%X msg=0x%X wp=0x%X\n", hwnd, msg, wp
continue
end
run
