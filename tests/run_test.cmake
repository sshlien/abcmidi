# Generic test runner for abcmidi golden-file tests.
#
# Required variables (passed via -D on the cmake command line):
#   TYPE     - one of: abc2midi, abc2abc, midi2abc, midistats, mftext,
#              yaps, midicopy, abcmatch, barloc (the barloc.txt that
#              abc2midi -c writes)
#   SAMPLE   - path to the input ABC sample file
#   GOLDEN   - path to the golden reference file
#   TMPDIR   - working directory for temporary outputs
#
#   ABC2MIDI, ABC2ABC, MIDI2ABC, MIDISTATS, MFTEXT, YAPS, MIDICOPY, ABCMATCH
#            - absolute paths to the binaries (only those needed for TYPE)
#
# Optional variables:
#   ABC2MIDI_TUNE, ABC2MIDI_ARGS - see abc2midi_to_mid() below
#   ABC2ABC_ARGS                 - extra arguments to abc2abc (CMake list)
#   ABC2MIDI_EXPECT_ERRORS       - true if abc2midi must exit 1 on SAMPLE
#                                  instead of 0
#   LAUNCHER                     - command (CMake list) that every program
#                                  is run with, such as valgrind and its
#                                  options; empty to run them directly
#
# Behaviour:
#   - Runs the requested binary (and any pipeline steps required to make the
#     output diffable, e.g. mftext for binary MIDI output).
#   - Strips non-deterministic lines (version banners, dates) from the output.
#   - If the environment variable ABCMIDI_UPDATE_GOLDEN is set, the filtered
#     output is written to GOLDEN (used to regenerate references after an
#     intentional behavioural change).
#   - Otherwise, the filtered output is compared with GOLDEN; on mismatch, a
#     unified diff is printed and the test fails.

cmake_minimum_required(VERSION 3.14)

if(NOT TYPE OR NOT SAMPLE OR NOT GOLDEN OR NOT TMPDIR)
  message(FATAL_ERROR "run_test.cmake: TYPE, SAMPLE, GOLDEN, TMPDIR are required")
endif()

file(MAKE_DIRECTORY "${TMPDIR}")

# Derive a unique per-test tag from the golden file name (which equals the
# unique test name).  Several tests share the same TYPE+SAMPLE (e.g. different
# tunes of demo.abc all run abc2midi on demo.abc), so basing the temporary
# file names on TYPE+sample would collide under parallel ctest.
get_filename_component(tag "${GOLDEN}" NAME_WE)

set(raw     "${TMPDIR}/${tag}.raw")
set(out     "${TMPDIR}/${tag}.out")
set(midfile "${TMPDIR}/${tag}.mid")

# --- Command helpers ---------------------------------------------------------

# Run a command with ${LAUNCHER}; abort with a detailed message on non-zero
# exit.
function(run_or_die)
  execute_process(
    COMMAND ${LAUNCHER} ${ARGN}
    RESULT_VARIABLE rc
    OUTPUT_VARIABLE captured_out
    ERROR_VARIABLE  captured_err
  )
  if(NOT rc EQUAL 0)
    message(FATAL_ERROR
      "Command failed (rc=${rc}):\n  ${ARGN}\n"
      "--- stdout ---\n${captured_out}\n"
      "--- stderr ---\n${captured_err}")
  endif()
endfunction()

# Run a command with ${LAUNCHER} and capture its stdout into a file.
function(run_to_file outfile)
  execute_process(
    COMMAND ${LAUNCHER} ${ARGN}
    OUTPUT_FILE "${outfile}"
    RESULT_VARIABLE rc
    ERROR_VARIABLE  captured_err
  )
  if(NOT rc EQUAL 0)
    message(FATAL_ERROR
      "Command failed (rc=${rc}):\n  ${ARGN}\n--- stderr ---\n${captured_err}")
  endif()
endfunction()

# Convert ${SAMPLE} to MIDI (writing ${midfile}).  abc2midi runs with
# -Werror, and without -quiet or -silent, which would hide some messages, so
# that any warning or error it reports on a sample fails the test: the
# samples are kept clean.  A sample that triggers an error on purpose is
# registered with EXPECT_ERRORS (ABC2MIDI_EXPECT_ERRORS here) and must then
# exit 1 instead, so that the flag has to be removed once the error is gone.
# abc2midi still writes a best-effort MIDI file in that case, which is
# compared with the golden as usual.
#
# ABC2MIDI_TUNE (set by the caller, possibly empty) selects a single tune by
# its X: reference number from a multi-tune file.  ABC2MIDI_ARGS (also possibly
# empty) forwards extra flags such as -PMAR.  Both are forwarded as CMake
# lists; when empty they expand to nothing.
function(abc2midi_to_mid)
  file(REMOVE "${midfile}")
  execute_process(
    COMMAND ${LAUNCHER} "${ABC2MIDI}" "${SAMPLE}" ${ABC2MIDI_TUNE}
            ${ABC2MIDI_ARGS} -o "${midfile}" -Werror
    RESULT_VARIABLE abc_rc
    OUTPUT_VARIABLE abc_out
    ERROR_VARIABLE  abc_err
  )
  if(ABC2MIDI_EXPECT_ERRORS)
    set(expected_rc 1)
  else()
    set(expected_rc 0)
  endif()
  if(NOT abc_rc STREQUAL "${expected_rc}")
    message(FATAL_ERROR
      "abc2midi exited with status ${abc_rc}, expected ${expected_rc}, "
      "on ${SAMPLE} ${ABC2MIDI_TUNE} ${ABC2MIDI_ARGS}:\n"
      "--- stdout ---\n${abc_out}\n--- stderr ---\n${abc_err}")
  endif()
  if(NOT EXISTS "${midfile}")
    message(FATAL_ERROR
      "abc2midi produced no MIDI for ${SAMPLE} (rc=${abc_rc}):\n"
      "--- stdout ---\n${abc_out}\n--- stderr ---\n${abc_err}")
  endif()
endfunction()

# Convert ${SAMPLE} to MIDI, then run ${bin} on the resulting MIDI file and
# capture its stdout.  Any extra arguments are inserted BEFORE the MIDI path
# (needed e.g. for "midi2abc -f <file>").
function(run_via_mid outfile bin)
  abc2midi_to_mid()
  run_to_file("${outfile}" "${bin}" ${ARGN} "${midfile}")
endfunction()

# Run ${bin} directly on ${SAMPLE} and capture its stdout.  Extra arguments
# are appended after the sample path.
function(run_on_sample outfile bin)
  run_to_file("${outfile}" "${bin}" "${SAMPLE}" ${ARGN})
endfunction()

# --- Dispatch: populate ${raw} based on TYPE ---------------------------------
#
# The binary path is derived from TYPE via TOUPPER + double-dereference:
# for TYPE=midistats, ${bin} resolves to ${MIDISTATS}.  The only exception is
# abc2midi, where we render the MIDI output through mftext for diffing — it
# is therefore an alias for the mftext test.

string(TOUPPER "${TYPE}" TYPE_UPPER)
if(TYPE STREQUAL "abc2midi")
  set(bin "${MFTEXT}")
else()
  set(bin "${${TYPE_UPPER}}")
endif()

if(TYPE MATCHES "^(abc2midi|mftext|midistats)$")
  run_via_mid("${raw}" "${bin}")
  if(TYPE STREQUAL "midistats")
    # Skip the value of -d but not the filename after -corestats (#117).
    run_to_file("${raw}.first" "${bin}" "${midfile}" -d 1 -corestats)
    run_to_file("${raw}.last" "${bin}" -d 1 -corestats "${midfile}")
    file(READ "${raw}.first" first)
    file(READ "${raw}.last" last)
    if(NOT first STREQUAL last OR last MATCHES "usage :")
      message(FATAL_ERROR "midistats changed output with the filename last:\n${last}")
    endif()

    # The unsupported -o option used to truncate an existing file (#111).
    set(dest "${TMPDIR}/${tag}.rejected")
    file(WRITE "${dest}" "keep")
    execute_process(
      COMMAND ${LAUNCHER} "${bin}" "${midfile}" -o "${dest}"
      RESULT_VARIABLE rc
      OUTPUT_VARIABLE stats
      ERROR_VARIABLE err
    )
    file(READ "${dest}" saved)
    if(NOT rc STREQUAL "1" OR NOT err MATCHES "-o is not supported" OR NOT stats STREQUAL ""
       OR NOT saved STREQUAL "keep")
      message(FATAL_ERROR
        "midistats -o should fail without writing output (rc=${rc}):\n${err}")
    endif()
  endif()

elseif(TYPE STREQUAL "midi2abc")
  run_via_mid("${raw}" "${bin}" -f)

  # A requested tempo of 60 turns eight quarter notes at 120 into eighths (#109).
  set(pulse "${TMPDIR}/${tag}_tempo")
  file(WRITE "${pulse}.abc" "X:1\nT:Pulse\nM:4/4\nL:1/4\nQ:1/4=120\nK:C\nCCCC|CCCC|\n")
  run_or_die("${ABC2MIDI}" "${pulse}.abc" -o "${pulse}.mid" -Werror)
  run_to_file("${pulse}.out" "${bin}" "${pulse}.mid" -Q 60 -sum)
  file(READ "${pulse}.out" converted)
  if(NOT converted MATCHES "\nQ:1/4=60\n" OR NOT converted MATCHES "\nCC CC CC CC[|]")
    message(FATAL_ERROR "midi2abc -Q 60 did not adjust tempo and note lengths:\n${converted}")
  endif()

  if(NOT converted MATCHES "Using 480 pulses per unit length")
    message(FATAL_ERROR "midi2abc -Q 60 reported the wrong unit length:\n${converted}")
  endif()
  run_to_file("${pulse}.out" "${bin}" "${pulse}.mid" -b 1 -sum)
  file(READ "${pulse}.out" converted)
  # abc2midi includes 26 trailing ticks: (8 * 480 + 26) / 8 = 483 whole pulses.
  if(NOT converted MATCHES "Using 483 pulses per unit length")
    message(FATAL_ERROR "midi2abc -b 1 reported the wrong unit length:\n${converted}")
  endif()
  # At 480 PPQN this gives 14 pulses per unit, fewer than half of 32.
  run_or_die("${bin}" "${pulse}.mid" -Q 2000 -ppu 32)

elseif(TYPE STREQUAL "abc2abc")
  run_on_sample("${raw}" "${bin}" ${ABC2ABC_ARGS})

elseif(TYPE STREQUAL "abcmatch")
  # -pitch_hist gives a short, deterministic, useful summary of the tune.
  run_on_sample("${raw}" "${bin}" -pitch_hist)

elseif(TYPE STREQUAL "yaps")
  set(psfile "${TMPDIR}/${tag}.ps")
  run_or_die("${bin}" "${SAMPLE}" -o "${psfile}")
  configure_file("${psfile}" "${raw}" COPYONLY)

elseif(TYPE STREQUAL "midicopy")
  # ABC -> MIDI -> midicopy -> mftext
  set(copied "${TMPDIR}/${tag}_copy.mid")
  abc2midi_to_mid()
  run_or_die("${bin}" "${midfile}" "${copied}")
  run_to_file("${raw}" "${MFTEXT}" "${copied}")

elseif(TYPE STREQUAL "barloc")
  # abc2midi -c only checks the tune and writes no MIDI file, but for a tune
  # of several tracks it writes the size of each bar of each track in
  # barloc.txt, in its working directory: it runs in a directory of its own.
  set(workdir "${TMPDIR}/${tag}")
  file(REMOVE_RECURSE "${workdir}")
  file(MAKE_DIRECTORY "${workdir}")
  execute_process(
    COMMAND ${LAUNCHER} "${ABC2MIDI}" "${SAMPLE}" ${ABC2MIDI_ARGS} -c -Werror
    WORKING_DIRECTORY "${workdir}"
    RESULT_VARIABLE abc_rc
    OUTPUT_VARIABLE abc_out
    ERROR_VARIABLE  abc_err
  )
  if(NOT abc_rc EQUAL 0 OR NOT EXISTS "${workdir}/barloc.txt")
    message(FATAL_ERROR
      "abc2midi -c exited with status ${abc_rc} on ${SAMPLE}, expected 0 "
      "and a barloc.txt:\n"
      "--- stdout ---\n${abc_out}\n--- stderr ---\n${abc_err}")
  endif()
  configure_file("${workdir}/barloc.txt" "${raw}" COPYONLY)

else()
  message(FATAL_ERROR "Unknown TYPE: ${TYPE}")
endif()

# --- Normalize: strip non-deterministic lines --------------------------------
#
# Each program prints a version line as the first line of stdout.  yaps
# PostScript output contains a CreationDate.  Filenames embedded in output
# (e.g. yaps "%%Title: /tmp/...") are also volatile and stripped.

file(READ "${raw}" content)

# Strip program version banners.  Two date forms are emitted across the
# binaries: "5.02 February 16 2025 abc2midi" (with day) and "5.03 April
# 2026 abc2midi" (month + year only) — the day number is optional.
# The month token must be capitalized to avoid matching PostScript lines
# like "0.8 setlinewidth 0 setlinecap" in yaps output.
string(REGEX REPLACE "[0-9]+\\.[0-9]+ +[A-Z][a-z]+ +([0-9]+ +)?[0-9]+ +[a-z2]+\n" "" content "${content}")

# Strip yaps PostScript volatile headers
string(REGEX REPLACE "%%Title:[^\n]*\n"        "%%Title: <stripped>\n"        content "${content}")
string(REGEX REPLACE "%%CreationDate:[^\n]*\n" "%%CreationDate: <stripped>\n" content "${content}")

# Strip absolute paths to TMPDIR (filenames embedded in some outputs)
string(REPLACE "${TMPDIR}/" "" content "${content}")

file(WRITE "${out}" "${content}")

# --- Update or compare -------------------------------------------------------

if(DEFINED ENV{ABCMIDI_UPDATE_GOLDEN})
  get_filename_component(golden_dir "${GOLDEN}" DIRECTORY)
  file(MAKE_DIRECTORY "${golden_dir}")
  file(WRITE "${GOLDEN}" "${content}")
  message(STATUS "Updated golden: ${GOLDEN}")
  return()
endif()

if(NOT EXISTS "${GOLDEN}")
  message(FATAL_ERROR
    "Golden file does not exist: ${GOLDEN}\n"
    "Run 'ABCMIDI_UPDATE_GOLDEN=1 ctest ...' to generate it.")
endif()

execute_process(
  COMMAND "${CMAKE_COMMAND}" -E compare_files "${out}" "${GOLDEN}"
  RESULT_VARIABLE diff_rc
  OUTPUT_QUIET
  ERROR_QUIET
)

if(NOT diff_rc EQUAL 0)
  execute_process(
    COMMAND diff -u "${GOLDEN}" "${out}"
    OUTPUT_VARIABLE diff_text
  )
  message(FATAL_ERROR
    "Output differs from golden ${GOLDEN}\n"
    "To accept the new output: ABCMIDI_UPDATE_GOLDEN=1 ctest ...\n"
    "${diff_text}")
endif()
