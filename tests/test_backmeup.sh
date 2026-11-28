#! /bin/sh
#
# Regression tests for the bmu core workflow, run with the bundled shunit2:
#
#   sh tests/test_backmeup.sh
#
# Two kinds of tests:
#
#  - testUserJourneyEndToEnd drives an install through backmeup.install.sh
#    with scripted answers, then exercises the full command set (dry-run,
#    backup, status, search, archive, unarchive) through the installed
#    copy - the only test covering install.sh/configure.sh at all.
#
#  - Everything else targets one command's behavior or edge case against
#    a shared sandbox (oneTimeSetUp), pre-populated by two real backup
#    runs (one file changed, one deleted) that also caught the two big
#    bugs fixed early in bmug2: openrsync dropping --delete with
#    --backup, and rsync >= 3.4 failing delete-phase backups into a deep
#    --backup-dir.
#
# Index/search tests are skipped (not failed) on machines without
# findutils, except where a test explicitly simulates that case.
#
# Detect test path
# ----------------
TESTS_PATH="`dirname \"$0\"`"
TESTS_PATH="`( cd \"$TESTS_PATH\" && pwd )`"
if [ -z "${TESTS_PATH}" ] ; then
  exit 1
fi
BMU_BIN_SRC="${TESTS_PATH}/../bin"

oneTimeSetUp() {
    SB="${SHUNIT_TMPDIR}/bmu"
    mkdir -p "${SB}/src/myproject/sub" "${SB}/sync/.locate.dir" "${SB}/sync-BP"
    # The real install.sh creates .bmumeta in SYNC/BackUp as a mounted-
    # disk sentinel; the sed-on-template shortcut below doesn't, so
    # drop the markers manually to match a real install's state.
    touch "${SB}/sync/.bmumeta" "${SB}/sync-BP/.bmumeta"
    cp -R "${BMU_BIN_SRC}" "${SB}/bin"
    sed -e "s|\${HOME}/Backups/rsyncBackup|${SB}/sync|" \
        "${SB}/bin/backmeup.setup.sh.template" > "${SB}/bin/backmeup.setup.sh"

    # run 1: initial backup
    echo "hello v1" > "${SB}/src/myproject/file1.txt"
    echo "doomed file" > "${SB}/src/myproject/sub/file2.txt"
    "${SB}/bin/backmeup.sh" "${SB}/src/myproject" > "${SB}/run1.log" 2>&1
    RUN1_EXIT=$?

    # rsync's quick check is mtime+size based: force a different mtime
    sleep 1

    # run 2: change one file, delete the other
    echo "hello v2 with different length" > "${SB}/src/myproject/file1.txt"
    rm "${SB}/src/myproject/sub/file2.txt"
    "${SB}/bin/backmeup.sh" "${SB}/src/myproject" > "${SB}/run2.log" 2>&1
    RUN2_EXIT=$?

    # the only B-<date> dir: run 1 starts from empty so only run 2 archives
    BKDIR=`ls -d "${SB}/sync-BP/myproject"/B-*/ 2>/dev/null | head -1`
    BKDIR=${BKDIR%/}

    # import the detected commands (BMU_CMDRSYNC, BMU_CMDUPDATEDB, ...)
    . "${SB}/bin/backmeup.setup.sh"
}

#
# full user journey: install, configure, backup, search, archive, restore
# -------------------------------------------------------------------------
# Everything above and below reuses a sandbox pre-configured by
# oneTimeSetUp with a hand-written setup file. This test instead drives
# the actual entry point a new user runs: backmeup.install.sh, answering
# its prompts exactly as a human would, then exercises the full command
# set through the installed copy. It is the only test covering
# install.sh/configure.sh/shellfunctions.sh at all, which matters: the
# two real configure.sh bugs found earlier (BMU_CMDRSYNC never written
# to the generated setup, and the "empy"/"empty" mkdir typo) were caught
# by hand-testing, not by the suite - this closes that coverage hole.

testUserJourneyEndToEnd() {
    # a realistic space-free layout, like the README's Quick start.
    # (Spaces in paths are covered separately by testWorksWithSpacesInPaths;
    # keeping them out here avoids a real, unrelated limitation: GNU
    # findutils' updatedb treats --localpaths as a space-*separated list*
    # of roots by design, so it cannot index a root whose own path
    # contains a space - confirmed independently of our scripts by
    # calling gupdatedb directly. Backup, search-via-filelist, migrate
    # and archive are unaffected; only glocate-backed search over such a
    # path is. Noted in docs/MANUAL.md.)
    l_home="${SHUNIT_TMPDIR}/journeyhome"
    l_checkout="${SHUNIT_TMPDIR}/journeycheckout"
    mkdir -p "${SHUNIT_TMPDIR}/journey" "${l_home}/usr" "${l_checkout}"
    cp -R "${BMU_BIN_SRC}/." "${l_checkout}"

    # Answers, in prompt order: SYNC (default, doesn't exist) -> y to
    # create; BACKUP (default) -> y; INDEX (default) -> y; INSTALL dir
    # (default, doesn't exist) -> y to create.
    printf '\ny\n\ny\n\ny\n\ny\n' | \
        HOME="${l_home}" "${l_checkout}/backmeup.install.sh" \
        > "${SHUNIT_TMPDIR}/journey/install.log" 2>&1
    assertEquals "install failed, see install.log" 0 $?

    l_bmu="${l_home}/usr/bmu/bin"
    assertTrue "install did not create ${l_bmu}/backmeup.sh" \
        "[ -x '${l_bmu}/backmeup.sh' ]"

    # regression guard for the two bugs found by hand: configure must
    # detect and persist both tools into the generated setup file
    grep -q 'BMU_CMDRSYNC="[^"]' "${l_bmu}/backmeup.setup.sh"
    assertTrue "configure did not persist a detected rsync" $?
    if [ -n "${BMU_CMDUPDATEDB}" ]; then
        grep -q 'BMU_CMDUPDATEDB="[^"]' "${l_bmu}/backmeup.setup.sh"
        assertTrue "configure did not persist a detected updatedb" $?
    fi

    l_src="${SHUNIT_TMPDIR}/journey/docs"
    mkdir -p "${l_src}/reports"
    echo "quarterly numbers v1" > "${l_src}/reports/report.pdf"
    echo "scratch notes" > "${l_src}/notes.txt"

    # preview first, like a cautious new user
    "${l_bmu}/backmeup.sh" --dry-run "${l_src}" \
        > "${SHUNIT_TMPDIR}/journey/dry.log" 2>&1
    assertEquals "dry-run failed, see dry.log" 0 $?
    grep -q "DRY RUN" "${SHUNIT_TMPDIR}/journey/dry.log"
    assertTrue "dry-run did not announce itself" $?
    assertFalse "dry-run already created the mirror" \
        "[ -e '${l_home}/Backups/rsyncBackup/docs' ]"

    # first real backup
    "${l_bmu}/backmeup.sh" "${l_src}" \
        > "${SHUNIT_TMPDIR}/journey/backup1.log" 2>&1
    assertEquals "first backup failed, see backup1.log" 0 $?

    sleep 1
    echo "quarterly numbers v2, corrected" > "${l_src}/reports/report.pdf"
    rm "${l_src}/notes.txt"
    "${l_bmu}/backmeup.sh" "${l_src}" \
        > "${SHUNIT_TMPDIR}/journey/backup2.log" 2>&1
    assertEquals "second backup failed, see backup2.log" 0 $?

    assertEquals "quarterly numbers v2, corrected" \
        "`cat \"${l_home}/Backups/rsyncBackup/docs/reports/report.pdf\" 2>/dev/null`"
    assertFalse "notes.txt still in the mirror after deletion" \
        "[ -e '${l_home}/Backups/rsyncBackup/docs/notes.txt' ]"

    l_snap=`ls -d "${l_home}/Backups/rsyncBackup-BP/docs"/B-*/ 2>/dev/null | head -1`
    l_snap="${l_snap%/}"
    assertNotNull "no snapshot recorded for the second backup" "${l_snap}"
    l_snapname=`basename "${l_snap}"`

    # status: a new user checking on things
    l_status=`"${l_bmu}/backmeup.status.sh" 2>&1`
    echo "${l_status}" | grep -q "^docs "
    assertTrue "status does not list the docs project" $?

    # index, then search for the current file and the deleted one. The
    # full-index search only exists with findutils installed; without it
    # there is no fallback for *live* files (only archived ones have a
    # filelist), so skip just this part on a machine without updatedb.
    "${l_bmu}/backmeup.updatedb.sh" > "${SHUNIT_TMPDIR}/journey/updatedb.log" 2>&1
    if [ -n "${BMU_CMDUPDATEDB}" ]; then
        assertEquals "updatedb failed, see updatedb.log" 0 $?
        # one pattern per call: multi-pattern locate semantics differ
        # across implementations (GNU/mlocate/plocate), and every other
        # test in this suite already sticks to the portable single form
        "${l_bmu}/backmeup.locate.sh" report.pdf 2>/dev/null \
            | grep -q "rsyncBackup/docs/reports/report.pdf"
        assertTrue "search misses the current report.pdf" $?
        "${l_bmu}/backmeup.locate.sh" notes.txt 2>/dev/null \
            | grep -q "rsyncBackup-BP/docs/B-.*/notes.txt"
        assertTrue "search misses the deleted notes.txt in history" $?
    fi

    # archive the (now old enough) snapshot, confirm it stays searchable
    sleep 1
    "${l_bmu}/backmeup.archive.sh" docs 0 \
        > "${SHUNIT_TMPDIR}/journey/archive.log" 2>&1
    assertEquals "archive failed, see archive.log" 0 $?
    assertTrue "archive did not produce a tarball" \
        "[ -f '${l_snap}.tar.gz' ]"
    "${l_bmu}/backmeup.locate.sh" notes.txt 2>/dev/null | grep -q "(archived)"
    assertTrue "archived notes.txt not found by search" $?

    # restore it back
    "${l_bmu}/backmeup.unarchive.sh" docs "${l_snapname}" \
        > "${SHUNIT_TMPDIR}/journey/unarchive.log" 2>&1
    assertEquals "unarchive failed, see unarchive.log" 0 $?
    assertTrue "snapshot not restored to a directory" "[ -d '${l_snap}' ]"
}

testInstallOffersToCreateCustomInstallDir() {
    # The install directory prompt used to be the only one of the four
    # directory prompts that didn't offer to create a missing directory
    # (back when it was split into a "base install path" question plus
    # this one) - it just printed "not existing installation path." and
    # exited, which only went unnoticed because every other test (and
    # the journey test above) pre-creates the default path or accepts
    # an already-existing default. Typing a custom, nonexistent path is
    # the scenario that actually exposed it; kept as its own test now
    # that there's a single install-directory question, not two.
    l_home="${SHUNIT_TMPDIR}/custominstdirhome"
    l_checkout="${SHUNIT_TMPDIR}/custominstdircheckout"
    mkdir -p "${l_home}" "${l_checkout}"
    cp -R "${BMU_BIN_SRC}/." "${l_checkout}"

    # Answers: SYNC (default) -> y; BACKUP (default) -> y; INDEX
    # (default) -> y; INSTALL dir -> a custom, nonexistent path, then y
    # to create it.
    printf '\ny\n\ny\n\ny\n%s\ny\n' "${l_home}/custom-installdir" | \
        HOME="${l_home}" "${l_checkout}/backmeup.install.sh" \
        > "${SHUNIT_TMPDIR}/custominstdir-install.log" 2>&1
    assertEquals "install with a custom install dir failed, see custominstdir-install.log" \
        0 $?
    assertTrue "custom install dir was not created" \
        "[ -d '${l_home}/custom-installdir' ]"
    assertTrue "install did not create backmeup.sh under the custom install dir" \
        "[ -x '${l_home}/custom-installdir/bin/backmeup.sh' ]"
}

testInstallAbortsCleanlyWhenConfigureFails() {
    # configure.sh can fail for any reason (declining to create a
    # directory, in this case); install.sh must abort immediately rather
    # than pressing on into `cp` with stale defaults from the template
    # and only noticing something was wrong several steps later.
    l_home="${SHUNIT_TMPDIR}/abortcleanlyhome"
    l_checkout="${SHUNIT_TMPDIR}/abortcleanlycheckout"
    mkdir -p "${l_home}" "${l_checkout}"
    cp -R "${BMU_BIN_SRC}/." "${l_checkout}"

    # Decline to create the SYNC directory (default, doesn't exist).
    printf '\nn\n' | \
        HOME="${l_home}" "${l_checkout}/backmeup.install.sh" \
        > "${SHUNIT_TMPDIR}/abortcleanly-install.log" 2>&1
    assertEquals "install must fail when configure.sh fails" 1 $?
    grep -q "configuration did not complete" "${SHUNIT_TMPDIR}/abortcleanly-install.log"
    assertTrue "no clear abort message when configure.sh fails" $?
    grep -q "^cp:" "${SHUNIT_TMPDIR}/abortcleanly-install.log"
    assertFalse "install attempted cp after configure.sh failed" $?
    assertFalse "backmeup.setup.sh written despite the failed configure run" \
        "[ -f '${l_checkout}/backmeup.setup.sh' ]"
}

testReinstallAtDefaultLocationPreservesExistingSettings() {
    # Real gap found and fixed: re-running install.sh from a fresh
    # checkout against an already-installed, real bmug2 used to
    # silently propose brand-new default SYNC/HISTORY/IndexDB paths -
    # exit 0, no warning - leaving the real backup history unreachable.
    # Common case here: same (default) install location, reinstalling
    # to refresh the scripts, everything already exists on disk from
    # the first install so every prompt's default is now accepted
    # immediately (no "shall I create it?" follow-up needed).
    l_home="${SHUNIT_TMPDIR}/reinstalldefaulthome"
    l_checkout1="${SHUNIT_TMPDIR}/reinstalldefaultcheckout1"
    l_checkout2="${SHUNIT_TMPDIR}/reinstalldefaultcheckout2"
    mkdir -p "${l_home}" "${l_checkout1}" "${l_checkout2}"
    cp -R "${BMU_BIN_SRC}/." "${l_checkout1}"
    cp -R "${BMU_BIN_SRC}/." "${l_checkout2}"

    printf '\ny\n\ny\n\ny\n\ny\n' | \
        HOME="${l_home}" "${l_checkout1}/backmeup.install.sh" \
        > "${SHUNIT_TMPDIR}/reinstalldefault-install1.log" 2>&1
    assertEquals "first install failed" 0 $?
    l_bmu="${l_home}/usr/bmu/bin"

    l_src="${SHUNIT_TMPDIR}/reinstalldefault/docs"
    mkdir -p "${l_src}"
    echo "real data" > "${l_src}/file.txt"
    "${l_bmu}/backmeup.sh" "${l_src}" > /dev/null 2>&1

    printf '\n\n\n\n' | \
        HOME="${l_home}" "${l_checkout2}/backmeup.install.sh" \
        > "${SHUNIT_TMPDIR}/reinstalldefault-install2.log" 2>&1
    assertEquals "reinstall must succeed, see reinstalldefault-install2.log" 0 $?
    grep -q "Found an existing install" "${SHUNIT_TMPDIR}/reinstalldefault-install2.log"
    assertTrue "reinstall did not report finding the existing install" $?

    "${l_bmu}/backmeup.status.sh" > "${SHUNIT_TMPDIR}/reinstalldefault-status.log" 2>&1
    grep -q "^docs " "${SHUNIT_TMPDIR}/reinstalldefault-status.log"
    assertTrue "existing project lost track of after reinstall" $?
}

testReinstallRefusesWhenCustomInstallDirHasDivergentSettings() {
    # The one case the preseeding above can't pre-empt: a custom
    # install dir typed interactively (no --install-dir= flag) that
    # already holds a real, differently-configured install. Must
    # refuse rather than silently overwrite it.
    l_home="${SHUNIT_TMPDIR}/reinstallrefusehome"
    l_checkout="${SHUNIT_TMPDIR}/reinstallrefusecheckout"
    l_custominstdir="${SHUNIT_TMPDIR}/reinstallrefuse-custominstdir"
    mkdir -p "${l_home}" "${l_checkout}" "${l_custominstdir}/bin"
    cp -R "${BMU_BIN_SRC}/." "${l_custominstdir}/bin"
    cp -R "${BMU_BIN_SRC}/." "${l_checkout}"

    l_realsync="${SHUNIT_TMPDIR}/reinstallrefuse-realsync"
    mkdir -p "${l_realsync}/.locate.dir" "${l_realsync}-BP"
    sed -e "s|\${HOME}/Backups/rsyncBackup|${l_realsync}|" \
        "${l_custominstdir}/bin/backmeup.setup.sh.template" > "${l_custominstdir}/bin/backmeup.setup.sh"

    # SYNC/BACKUP/INDEX defaults are unseeded (generic template
    # defaults, under this test's own fresh $HOME) so each needs a
    # create-confirmation; the install dir answer is the existing
    # custom path itself, which needs none (it already exists).
    printf '\ny\n\ny\n\ny\n%s\n' "${l_custominstdir}" | \
        HOME="${l_home}" "${l_checkout}/backmeup.install.sh" \
        > "${SHUNIT_TMPDIR}/reinstallrefuse-install.log" 2>&1
    assertEquals "must refuse rather than silently overwrite divergent settings" \
        1 $?
    grep -q "already has a real bmug2 install with" \
        "${SHUNIT_TMPDIR}/reinstallrefuse-install.log"
    assertTrue "no clear refusal message" $?
    grep -q "${l_realsync}" "${l_custominstdir}/bin/backmeup.setup.sh"
    assertTrue "existing install's real settings were overwritten despite the refusal" $?
}

testReinstallViaInstallDirFlagPreservesExistingSettings() {
    # --install-dir= is knowable before configure.sh even runs (unlike
    # the interactive case), so this should preseed automatically -
    # every prompt's default already matches the real existing config,
    # so accepting all of them reproduces it exactly rather than
    # diverging.
    l_home="${SHUNIT_TMPDIR}/reinstallflaghome"
    l_checkout="${SHUNIT_TMPDIR}/reinstallflagcheckout"
    l_custominstdir="${SHUNIT_TMPDIR}/reinstallflag-custominstdir"
    mkdir -p "${l_home}" "${l_checkout}" "${l_custominstdir}/bin"
    cp -R "${BMU_BIN_SRC}/." "${l_custominstdir}/bin"
    cp -R "${BMU_BIN_SRC}/." "${l_checkout}"

    l_realsync="${SHUNIT_TMPDIR}/reinstallflag-realsync"
    mkdir -p "${l_realsync}/.locate.dir" "${l_realsync}-BP"
    sed -e "s|\${HOME}/Backups/rsyncBackup|${l_realsync}|" \
        "${l_custominstdir}/bin/backmeup.setup.sh.template" > "${l_custominstdir}/bin/backmeup.setup.sh"

    l_src="${SHUNIT_TMPDIR}/reinstallflag/proj"
    mkdir -p "${l_src}"
    echo "real data" > "${l_src}/file.txt"
    "${l_custominstdir}/bin/backmeup.sh" "${l_src}" > /dev/null 2>&1

    printf '\n\n\n' | \
        HOME="${l_home}" "${l_checkout}/backmeup.install.sh" \
        --install-dir="${l_custominstdir}" \
        > "${SHUNIT_TMPDIR}/reinstallflag-install.log" 2>&1
    assertEquals "flag-based reinstall must succeed, see reinstallflag-install.log" \
        0 $?
    grep -q "Found an existing install" "${SHUNIT_TMPDIR}/reinstallflag-install.log"
    assertTrue "did not detect the existing install via --install-dir=" $?
    grep -q "${l_realsync}" "${l_custominstdir}/bin/backmeup.setup.sh"
    assertTrue "real settings lost after flag-based reinstall" $?
    "${l_custominstdir}/bin/backmeup.status.sh" > "${SHUNIT_TMPDIR}/reinstallflag-status.log" 2>&1
    grep -q "^proj " "${SHUNIT_TMPDIR}/reinstallflag-status.log"
    assertTrue "existing project lost track of after flag-based reinstall" $?
}

testConfigureRejectsNonAbsoluteDirectoryAnswer() {
    # Real corruption found in the wild: a user copy-pasted a shown
    # default including its surrounding parens, typing "(/some/path" as
    # their answer. The old behavior accepted it as if it were "not a dir
    # yet", offered to create it, and mkdir -p happily created a literal
    # directory named "(/some/path" (interpreted as relative, since it
    # doesn't start with /) - then persisted that garbage into
    # backmeup.setup.sh forever, corrupting every later run that reads it
    # back. A plain relative path has the same problem and would also
    # silently break later under cron (different working directory).
    #
    # The rejection itself now re-prompts (see
    # testConfigureRepromptsOnNonAbsoluteAnswerInsteadOfAborting) rather
    # than exiting outright, so this test's bad answer is followed by
    # nothing else on stdin: EOF makes the re-prompt fall back to the
    # true default, which then hits the ordinary "not a dir yet, shall I
    # create it?" flow and - with no more input available - declines and
    # exits, same end state (reject, don't persist) via a friendlier path.
    l_home="${SHUNIT_TMPDIR}/rejectbadpathhome"
    l_checkout="${SHUNIT_TMPDIR}/rejectbadpathcheckout"
    mkdir -p "${l_home}" "${l_checkout}"
    cp -R "${BMU_BIN_SRC}/." "${l_checkout}"

    # Answer the SYNC directory prompt with a corrupted-looking value.
    printf '(/Users/nobody/rsyncBackup\n' | \
        HOME="${l_home}" "${l_checkout}/backmeup.install.sh" \
        > "${SHUNIT_TMPDIR}/rejectbadpath-install.log" 2>&1
    assertEquals "must reject a non-absolute directory answer" 1 $?
    grep -q "must be an absolute path" "${SHUNIT_TMPDIR}/rejectbadpath-install.log"
    assertTrue "no clear message rejecting the bad path" $?
    assertFalse "backmeup.setup.sh written despite the rejected answer" \
        "[ -f '${l_checkout}/backmeup.setup.sh' ]"
}

testConfigureRepromptsOnNonAbsoluteAnswerInsteadOfAborting() {
    # Real report from a live run: after answering SYNC and BackUp with
    # the usual "blank to accept default, y to confirm creation"
    # two-step, the user typed a lone "y" at the IndexDB prompt itself -
    # muscle memory from the two prior y/N confirmations - which isn't an
    # absolute path. The previous behavior (a hard `exit 1` from inside
    # bmuPromptValue) aborted the *entire* configure run on that single
    # stray keystroke, forcing a full restart even though SYNC and BackUp
    # had already been answered correctly. It must instead re-prompt the
    # same question and let the install continue to a normal success.
    l_home="${SHUNIT_TMPDIR}/repromptbadanswerhome"
    l_checkout="${SHUNIT_TMPDIR}/repromptbadanswercheckout"
    mkdir -p "${l_home}/usr" "${l_checkout}"
    cp -R "${BMU_BIN_SRC}/." "${l_checkout}"

    # SYNC: blank+y: BackUp: blank+y; IndexDB: "y" (mistake) -> rejected,
    # re-prompted -> blank+y; INSTDIR: blank+y.
    printf '\ny\n\ny\ny\n\ny\n\ny\n' | \
        HOME="${l_home}" "${l_checkout}/backmeup.install.sh" \
        > "${SHUNIT_TMPDIR}/repromptbadanswer-install.log" 2>&1
    assertEquals "install should recover and succeed, see repromptbadanswer-install.log" \
        0 $?
    grep -q "must be an absolute path (starting with /): y" \
        "${SHUNIT_TMPDIR}/repromptbadanswer-install.log"
    assertTrue "the bad IndexDB answer was not caught and rejected" $?
    l_reprompts=`grep -c "Please type the IndexDB directory:" \
        "${SHUNIT_TMPDIR}/repromptbadanswer-install.log"`
    assertEquals "IndexDB question should be shown twice (reject, then retry)" \
        2 "${l_reprompts}"
    assertTrue "install did not create ${l_home}/usr/bmu/bin/backmeup.sh" \
        "[ -x '${l_home}/usr/bmu/bin/backmeup.sh' ]"
}

testInstallCopiesOnlyRealFilesNoHousekeepingCruft() {
    # configure.sh's own write-out leaves a backmeup.setup.sh.old backup
    # of the previous config in the SOURCE checkout by design (run it
    # twice to actually produce one) - install.sh copying the whole
    # source directory used to bring .old (and .template, and any stray
    # hand-made backup file) along into the installed copy too, none of
    # which have any purpose there. Also checks the new explanatory
    # header lands in the generated setup.sh, answering the "why can't I
    # just run this file" confusion directly in the file itself.
    l_home="${SHUNIT_TMPDIR}/cleaninstallhome"
    l_checkout="${SHUNIT_TMPDIR}/cleaninstallcheckout"
    mkdir -p "${l_home}/usr" "${l_checkout}"
    cp -R "${BMU_BIN_SRC}/." "${l_checkout}"
    # a stray hand-made backup, the kind a manual edit can leave behind
    echo "leftover" > "${l_checkout}/backmeup.setup.sh.bak"

    printf '\ny\n\ny\n\ny\n\ny\n' | \
        HOME="${l_home}" "${l_checkout}/backmeup.install.sh" > /dev/null 2>&1
    assertEquals "first install failed" 0 $?
    # reconfigure once more so backmeup.setup.sh.old actually gets created
    printf '\n\n\n\n' | \
        HOME="${l_home}" "${l_checkout}/backmeup.configure.sh" > /dev/null 2>&1
    assertTrue "expected backmeup.setup.sh.old to exist after reconfiguring" \
        "[ -f '${l_checkout}/backmeup.setup.sh.old' ]"
    assertFalse "backmeup.setup.sh.new left behind after configure.sh finished" \
        "[ -f '${l_checkout}/backmeup.setup.sh.new' ]"

    l_bmu="${l_home}/usr/bmu/bin"
    assertTrue "install did not create backmeup.sh" "[ -x '${l_bmu}/backmeup.sh' ]"
    assertTrue "install did not copy the live setup file" \
        "[ -f '${l_bmu}/backmeup.setup.sh' ]"
    assertFalse "install copied backmeup.setup.sh.old into the install dir" \
        "[ -f '${l_bmu}/backmeup.setup.sh.old' ]"
    assertFalse "install copied a stray .bak file into the install dir" \
        "[ -f '${l_bmu}/backmeup.setup.sh.bak' ]"

    grep -q "do not run this file directly" "${l_bmu}/backmeup.setup.sh"
    assertTrue "generated setup.sh is missing the explanatory header" $?
}

testConfigureExplainsDestinationsAndDefaultIsNotNamedTmp() {
    # The default used to be "${HOME}/tmp/rsyncBackup" - not literally
    # /tmp (not auto-cleared by the OS), but the name alone reads as
    # "disposable" to anyone glancing at the prompt and hitting enter.
    # Also checks the explanatory tips actually appear, so a user is
    # told what each directory is for and where the two kinds (data vs.
    # the program itself) should live, not just handed bare prompts.
    l_home="${SHUNIT_TMPDIR}/tipshome"
    l_checkout="${SHUNIT_TMPDIR}/tipscheckout"
    mkdir -p "${l_home}/usr" "${l_checkout}"
    cp -R "${BMU_BIN_SRC}/." "${l_checkout}"

    printf '\ny\n\ny\n\ny\n\ny\n' | \
        HOME="${l_home}" "${l_checkout}/backmeup.install.sh" \
        > "${SHUNIT_TMPDIR}/tips-install.log" 2>&1
    assertEquals "install failed, see tips-install.log" 0 $?

    grep -q "readily available" "${SHUNIT_TMPDIR}/tips-install.log"
    assertTrue "no tip explaining where the data directories should live" $?
    grep -q "PROGRAM itself lives, not your data" "${SHUNIT_TMPDIR}/tips-install.log"
    assertTrue "no tip distinguishing the install dir from the data dirs" $?

    grep -q "Please type the SYNC directory: (${l_home}/Backups/rsyncBackup)" \
        "${SHUNIT_TMPDIR}/tips-install.log"
    assertTrue "default SYNC directory is not under Backups/" $?
    grep -q "tmp/rsyncBackup" "${SHUNIT_TMPDIR}/tips-install.log"
    assertFalse "default SYNC directory still suggests a tmp/ path" $?
}

testConfigurePersistsVersionMarker() {
    l_home="${SHUNIT_TMPDIR}/versionhome"
    l_checkout="${SHUNIT_TMPDIR}/versioncheckout"
    mkdir -p "${l_home}/usr" "${l_checkout}"
    cp -R "${BMU_BIN_SRC}/." "${l_checkout}"

    printf '\ny\n\ny\n\ny\n\ny\n' | \
        HOME="${l_home}" "${l_checkout}/backmeup.install.sh" > /dev/null 2>&1
    assertEquals "install failed" 0 $?

    grep -q '^BMU_VERSION="[0-9]*\.[0-9]*\.[0-9]*"$' \
        "${l_home}/usr/bmu/bin/backmeup.setup.sh"
    assertTrue "no BMU_VERSION persisted into the generated setup file" $?
}

testConfigureReconfigureDoesNotInheritStaleVersion() {
    # BMU_VERSION is deliberately NOT sourced from the existing
    # setup.sh like every other setting (see the comment in
    # backmeup.configure.sh) - it must always be the version of the
    # configure.sh that's actually running, so a reconfigure reports
    # the current code's version, not whatever was there when the
    # install was first set up. Verified here by hand-corrupting the
    # persisted value to something obviously stale before reconfiguring.
    l_home="${SHUNIT_TMPDIR}/staleversionhome"
    l_checkout="${SHUNIT_TMPDIR}/staleversioncheckout"
    mkdir -p "${l_home}/usr" "${l_checkout}"
    cp -R "${BMU_BIN_SRC}/." "${l_checkout}"

    printf '\ny\n\ny\n\ny\n\ny\n' | \
        HOME="${l_home}" "${l_checkout}/backmeup.install.sh" > /dev/null 2>&1
    assertEquals "install failed" 0 $?

    l_setup="${l_home}/usr/bmu/bin/backmeup.setup.sh"
    sed -e 's/^BMU_VERSION=.*/BMU_VERSION="0.0.1"/' "${l_setup}" > "${l_setup}.tmp"
    mv "${l_setup}.tmp" "${l_setup}"
    grep -q 'BMU_VERSION="0.0.1"' "${l_setup}"
    assertTrue "test setup itself is broken: stale version wasn't injected" $?

    # reconfigure: all directories already exist, blank accepts default
    printf '\n\n\n\n' | \
        HOME="${l_home}" "${l_home}/usr/bmu/bin/backmeup.configure.sh" > /dev/null 2>&1
    assertEquals "reconfigure failed" 0 $?

    grep -q 'BMU_VERSION="0.0.1"' "${l_setup}"
    assertFalse "reconfigure inherited the stale persisted version" $?
    grep -q '^BMU_VERSION="[0-9]*\.[0-9]*\.[0-9]*"$' "${l_setup}"
    assertTrue "reconfigure did not persist a real version" $?
}

testBackmeupShrcGeneratedIdempotentPath() {
    l_home="${SHUNIT_TMPDIR}/shrcpathhome"
    l_checkout="${SHUNIT_TMPDIR}/shrcpathcheckout"
    mkdir -p "${l_home}/usr" "${l_checkout}"
    cp -R "${BMU_BIN_SRC}/." "${l_checkout}"

    printf '\ny\n\ny\n\ny\n\ny\nn\nn\n' | \
        HOME="${l_home}" "${l_checkout}/backmeup.install.sh" > /dev/null 2>&1
    l_bmu="${l_home}/usr/bmu"
    assertTrue "backmeup_shrc was not generated" "[ -f '${l_bmu}/backmeup_shrc' ]"

    # sourcing it twice must not add the bin dir to PATH twice
    l_pathcount=`sh -c ". '${l_bmu}/backmeup_shrc'; . '${l_bmu}/backmeup_shrc'; echo \\"\\$PATH\\"" \
        | tr ':' '\n' | grep -c "^${l_bmu}/bin$"`
    assertEquals "install bin dir must appear exactly once in PATH" 1 `expr ${l_pathcount}`
}

testInstallOffersRcIntegrationAndAppendsOnce() {
    l_home="${SHUNIT_TMPDIR}/rcappendhome"
    l_checkout="${SHUNIT_TMPDIR}/rcappendcheckout"
    mkdir -p "${l_home}/usr" "${l_checkout}"
    cp -R "${BMU_BIN_SRC}/." "${l_checkout}"
    touch "${l_home}/.zshrc"

    SHELL=/bin/zsh
    export SHELL
    # configure.sh only shows the replication prompt when rclone or
    # proton-drive is present - without either, it prints "skipping"
    # and emits no prompt, so the `n` must be omitted or it lands on
    # the rc-append question and the y is never read.
    l_replicate_prompt=""
    if command -v rclone > /dev/null 2>&1 || command -v proton-drive > /dev/null 2>&1; then
        l_replicate_prompt="n\n"
    fi
    printf "\ny\n\ny\n\ny\n\ny\n${l_replicate_prompt}y\n" | \
        HOME="${l_home}" "${l_checkout}/backmeup.install.sh" \
        > "${SHUNIT_TMPDIR}/rcappend-install.log" 2>&1
    assertEquals "install failed, see rcappend-install.log" 0 $?
    unset SHELL

    l_rcline=". \"${l_home}/usr/bmu/backmeup_shrc\""
    l_count=`grep -Fc "${l_rcline}" "${l_home}/.zshrc"`
    assertEquals "rc line must appear exactly once" 1 `expr ${l_count}`
    grep -qF "${l_rcline}" "${SHUNIT_TMPDIR}/rcappend-install.log"
    assertTrue "the proposed line was not shown before confirming" $?
}

testInstallRcIntegrationDeclineDoesNotFailInstall() {
    l_home="${SHUNIT_TMPDIR}/rcdeclinehome"
    l_checkout="${SHUNIT_TMPDIR}/rcdeclinecheckout"
    mkdir -p "${l_home}/usr" "${l_checkout}"
    cp -R "${BMU_BIN_SRC}/." "${l_checkout}"
    touch "${l_home}/.zshrc"

    SHELL=/bin/zsh
    export SHELL
    printf '\ny\n\ny\n\ny\n\ny\nn\nn\n' | \
        HOME="${l_home}" "${l_checkout}/backmeup.install.sh" > /dev/null 2>&1
    assertEquals "declining rc integration must not fail the install" 0 $?
    unset SHELL

    assertFalse "rc file was modified despite declining" \
        "[ -s '${l_home}/.zshrc' ]"
}

testInstallRcIntegrationIdempotentOnRerun() {
    l_home="${SHUNIT_TMPDIR}/rcrerunhome"
    l_checkout="${SHUNIT_TMPDIR}/rcreruncheckout"
    mkdir -p "${l_home}/usr" "${l_checkout}"
    cp -R "${BMU_BIN_SRC}/." "${l_checkout}"
    touch "${l_home}/.zshrc"

    SHELL=/bin/zsh
    export SHELL
    l_replicate_prompt=""
    if command -v rclone > /dev/null 2>&1 || command -v proton-drive > /dev/null 2>&1; then
        l_replicate_prompt="n\n"
    fi
    printf "\ny\n\ny\n\ny\n\ny\n${l_replicate_prompt}y\n" | \
        HOME="${l_home}" "${l_checkout}/backmeup.install.sh" > /dev/null 2>&1
    # second run: all directories already exist (blank accepts default),
    # decline replication again if available, answer y to the rc prompt
    printf "\n\n\n\n${l_replicate_prompt}y\n" | \
        HOME="${l_home}" "${l_checkout}/backmeup.install.sh" \
        > "${SHUNIT_TMPDIR}/rcrerun-install.log" 2>&1
    assertEquals "second install run failed" 0 $?
    unset SHELL

    l_rcline=". \"${l_home}/usr/bmu/backmeup_shrc\""
    l_count=`grep -Fc "${l_rcline}" "${l_home}/.zshrc"`
    assertEquals "rc line must still appear exactly once after rerun" 1 `expr ${l_count}`
    grep -q "already present" "${SHUNIT_TMPDIR}/rcrerun-install.log"
    assertTrue "rerun did not report the rc line as already present" $?
}

testConfigureOffersReplicationSetupAndPersistsIt() {
    if ! command -v rclone > /dev/null 2>&1; then
        startSkipping
    fi
    l_home="${SHUNIT_TMPDIR}/replicatesetuphome"
    l_checkout="${SHUNIT_TMPDIR}/replicatesetupcheckout"
    mkdir -p "${l_home}/usr" "${l_checkout}"
    cp -R "${BMU_BIN_SRC}/." "${l_checkout}"

    # If proton-drive is ALSO on this machine's PATH, configure.sh asks
    # one extra "which backend?" question before the two destination
    # prompts - answer "1" (rclone) so this test stays deterministic
    # whether or not proton-drive happens to be installed here too.
    l_bmu_backend_answer=""
    if command -v proton-drive > /dev/null 2>&1; then
        l_bmu_backend_answer="1\n"
    fi
    printf "\ny\n\ny\n\ny\n\ny\ny\n${l_bmu_backend_answer}remote:bucket/sync\nremote:bucket/sync-BP\n" | \
        HOME="${l_home}" "${l_checkout}/backmeup.install.sh" \
        > "${SHUNIT_TMPDIR}/replicatesetup-install.log" 2>&1
    assertEquals "install failed, see replicatesetup-install.log" 0 $?

    l_setup="${l_home}/usr/bmu/bin/backmeup.setup.sh"
    l_rclone="$(command -v rclone)"
    grep -q "BMU_CMDREPLICATE=\"${l_rclone} sync\"" "${l_setup}"
    assertTrue "replication command was not persisted as an absolute path" $?
    grep -q 'BMU_REPLICATE_REMOTE_SYNC="remote:bucket/sync"' "${l_setup}"
    assertTrue "remote SYNC destination was not persisted" $?
    grep -q 'BMU_REPLICATE_REMOTE_BACKUPS="remote:bucket/sync-BP"' "${l_setup}"
    assertTrue "remote BackUp destination was not persisted" $?
    grep -q 'BMU_REPLICATE_BACKEND="rclone"' "${l_setup}"
    assertTrue "backend was not recorded as rclone" $?
    grep -q 'BMU_REPLICATE_PROTON_BIN=""' "${l_setup}"
    assertTrue "choosing rclone leaked a proton backend value" $?
}

testConfigureOffersProtonBackendAndPersistsIt() {
    # A fake proton-drive is prepended to PATH (not relying on the real
    # CLI being installed) so this test is deterministic in CI and on
    # any dev machine alike, regardless of whether rclone also happens
    # to be on the real PATH here - if it is, configure.sh asks one
    # extra "which backend?" question first, answered "2" (proton).
    l_home="${SHUNIT_TMPDIR}/protonsetuphome"
    l_checkout="${SHUNIT_TMPDIR}/protonsetupcheckout"
    l_fakepath="${SHUNIT_TMPDIR}/protonsetup-fakepath"
    mkdir -p "${l_home}/usr" "${l_checkout}" "${l_fakepath}"
    cp -R "${BMU_BIN_SRC}/." "${l_checkout}"
    cp "${TESTS_PATH}/fake-proton-drive.sh" "${l_fakepath}/proton-drive"
    chmod +x "${l_fakepath}/proton-drive"

    l_bmu_backend_answer=""
    if command -v rclone > /dev/null 2>&1; then
        l_bmu_backend_answer="2\n"
    fi
    printf "\ny\n\ny\n\ny\n\ny\ny\n${l_bmu_backend_answer}\n" | \
        HOME="${l_home}" PATH="${l_fakepath}:${PATH}" "${l_checkout}/backmeup.install.sh" \
        > "${SHUNIT_TMPDIR}/protonsetup-install.log" 2>&1
    assertEquals "install failed, see protonsetup-install.log" 0 $?

    l_setup="${l_home}/usr/bmu/bin/backmeup.setup.sh"
    grep -q 'BMU_REPLICATE_BACKEND="proton"' "${l_setup}"
    assertTrue "backend was not recorded as proton" $?
    grep -q "BMU_REPLICATE_PROTON_BIN=\"${l_fakepath}/proton-drive\"" "${l_setup}"
    assertTrue "proton-drive was not persisted as an absolute path" $?
    grep -q "BMU_REPLICATE_PROTON_REMOTE=\"/bmug2/`hostname -s 2>/dev/null`\"" "${l_setup}"
    assertTrue "default remote path was not persisted" $?
    grep -q 'BMU_CMDREPLICATE=""' "${l_setup}"
    assertTrue "choosing proton leaked an rclone backend value" $?
}

testConfigureSkipsReplicationSetupWhenDeclined() {
    if ! command -v rclone > /dev/null 2>&1; then
        startSkipping
    fi
    l_home="${SHUNIT_TMPDIR}/replicatedeclinehome"
    l_checkout="${SHUNIT_TMPDIR}/replicatedeclinecheckout"
    mkdir -p "${l_home}/usr" "${l_checkout}"
    cp -R "${BMU_BIN_SRC}/." "${l_checkout}"

    printf '\ny\n\ny\n\ny\n\ny\nn\n' | \
        HOME="${l_home}" "${l_checkout}/backmeup.install.sh" \
        > "${SHUNIT_TMPDIR}/replicatedecline-install.log" 2>&1
    assertEquals "install failed, see replicatedecline-install.log" 0 $?

    grep -q 'BMU_CMDREPLICATE=""' "${l_home}/usr/bmu/bin/backmeup.setup.sh"
    assertTrue "replication was configured despite declining" $?
}

#
# non-interactive configure.sh (a GUI, or any scripted caller, drives
# this instead of scripted stdin)
# ---------------------------------------------------------------------

testConfigureNonInteractiveFlagsSkipPrompts() {
    # The test that actually proves non-interactivity: empty stdin, so
    # any prompt this run didn't mean to skip would hang or fail on
    # read, not just "happen to be granted an unused answer".
    l_home="${SHUNIT_TMPDIR}/noninteractivehome"
    l_checkout="${SHUNIT_TMPDIR}/noninteractivecheckout"
    mkdir -p "${l_checkout}"
    cp -R "${BMU_BIN_SRC}/." "${l_checkout}"

    # capability detection, not OS detection (same idiom as BMU_CMDRSYNC
    # etc.): GNU coreutils' timeout isn't installed by default on macOS,
    # only Linux - an empty l_bmu_timeout below just vanishes from the
    # command line, so this degrades to running unguarded rather than
    # failing outright where neither is available.
    l_bmu_timeout=""
    if command -v timeout > /dev/null 2>&1; then
        l_bmu_timeout="timeout 15"
    elif command -v gtimeout > /dev/null 2>&1; then
        l_bmu_timeout="gtimeout 15"
    fi
    ${l_bmu_timeout} "${l_checkout}/backmeup.install.sh" \
        --sync-dir="${l_home}/data/sync" \
        --backup-dir="${l_home}/data/sync-BP" \
        --index-dir="${l_home}/data/sync/.locate.dir" \
        --install-dir="${l_home}/data/usr/bmu" \
        < /dev/null > "${SHUNIT_TMPDIR}/noninteractive-install.log" 2>&1
    assertEquals "non-interactive install failed, see noninteractive-install.log" \
        0 $?

    l_bmu="${l_home}/data/usr/bmu/bin"
    assertTrue "install did not create ${l_bmu}/backmeup.sh" \
        "[ -x '${l_bmu}/backmeup.sh' ]"
    grep -q 'BMU_DIRRSYNC="'"${l_home}"'/data/sync"' "${l_bmu}/backmeup.setup.sh"
    assertTrue "flagged SYNC dir was not persisted" $?
    grep -q "Non-interactive run: skipping optional replication setup" \
        "${SHUNIT_TMPDIR}/noninteractive-install.log"
    assertTrue "non-interactive run did not auto-skip the replication prompt" $?
    grep -q 'BMU_CMDREPLICATE=""' "${l_bmu}/backmeup.setup.sh"
    assertTrue "replication got configured despite a non-interactive run" $?
}

testConfigurePartialFlagsStillPromptForRest() {
    # SYNC/BackUp flagged; IndexDB/INSTDIR still answered interactively
    # - proves the two modes can mix in one run.
    l_home="${SHUNIT_TMPDIR}/partialflagshome"
    l_checkout="${SHUNIT_TMPDIR}/partialflagscheckout"
    mkdir -p "${l_home}/usr" "${l_checkout}"
    cp -R "${BMU_BIN_SRC}/." "${l_checkout}"

    printf '\ny\ny\n\ny\n' | \
        HOME="${l_home}" "${l_checkout}/backmeup.install.sh" \
        --sync-dir="${l_home}/flagged-sync" \
        --backup-dir="${l_home}/flagged-sync-BP" \
        > "${SHUNIT_TMPDIR}/partialflags-install.log" 2>&1
    assertEquals "partial-flags install failed, see partialflags-install.log" \
        0 $?

    l_setup="${l_home}/usr/bmu/bin/backmeup.setup.sh"
    grep -q 'BMU_DIRRSYNC="'"${l_home}"'/flagged-sync"' "${l_setup}"
    assertTrue "flagged SYNC dir was not persisted" $?
    grep -q 'BMU_DIRDBLOCATE="'"${l_home}"'/flagged-sync/.locate.dir"' "${l_setup}"
    assertTrue "prompted IndexDB dir (under the flagged SYNC default) was not persisted" $?
}

testConfigureRejectsRelativePathFlag() {
    l_checkout="${SHUNIT_TMPDIR}/relativeflagcheckout"
    mkdir -p "${l_checkout}"
    cp -R "${BMU_BIN_SRC}/." "${l_checkout}"

    "${l_checkout}/backmeup.configure.sh" --sync-dir=relative/path \
        < /dev/null > "${SHUNIT_TMPDIR}/relativeflag.log" 2>&1
    assertEquals "must reject a relative --sync-dir value" 1 $?
    grep -q "must be an absolute path" "${SHUNIT_TMPDIR}/relativeflag.log"
    assertTrue "no clear message rejecting the relative flag value" $?
}

#
# mount-point guard: refuse rather than silently write to the system
# disk when SYNC/HISTORY's drive isn't actually mounted
# ---------------------------------------------------------------------

testConfigureCapturesMountPointsAndNormalRunStillSucceeds() {
    # Proves two things with one install: configure.sh really does
    # capture a non-empty mount point for both directories (so the
    # guard below has something real to compare against), and a
    # completely ordinary run - same filesystem, nothing unplugged -
    # is not a false positive.
    l_home="${SHUNIT_TMPDIR}/mountcapturehome"
    l_checkout="${SHUNIT_TMPDIR}/mountcapturecheckout"
    mkdir -p "${l_checkout}"
    cp -R "${BMU_BIN_SRC}/." "${l_checkout}"

    "${l_checkout}/backmeup.install.sh" \
        --sync-dir="${l_home}/sync" --backup-dir="${l_home}/sync-BP" \
        --index-dir="${l_home}/sync/.locate.dir" --install-dir="${l_home}/usr/bmu" \
        < /dev/null > "${SHUNIT_TMPDIR}/mountcapture-install.log" 2>&1
    assertEquals "install failed, see mountcapture-install.log" 0 $?

    l_setup="${l_home}/usr/bmu/bin/backmeup.setup.sh"
    l_mount=`grep '^BMU_DIRRSYNC_MOUNT=' "${l_setup}" | sed 's/^[^=]*=//'`
    assertNotEquals "BMU_DIRRSYNC_MOUNT was not captured" '""' "${l_mount}"
    l_mount=`grep '^BMU_DIRBACKUPS_MOUNT=' "${l_setup}" | sed 's/^[^=]*=//'`
    assertNotEquals "BMU_DIRBACKUPS_MOUNT was not captured" '""' "${l_mount}"

    l_src="${l_home}/src/mountokproj"
    mkdir -p "${l_src}"
    echo "fine" > "${l_src}/fine.txt"
    "${l_home}/usr/bmu/bin/backmeup.sh" "${l_src}" \
        > "${SHUNIT_TMPDIR}/mountcapture-run.log" 2>&1
    assertEquals "a normal run must not be refused by the mount guard, see mountcapture-run.log" \
        0 $?
    assertTrue "fine.txt did not reach the mirror" \
        "[ -f '${l_home}/sync/mountokproj/fine.txt' ]"
}

testBackupRefusesWhenDestinationNotOnConfiguredMount() {
    # Simulates the real bug: the drive recorded at configure time is
    # no longer what's actually there (e.g. unplugged, with its
    # mountpoint directory silently still present and writable on the
    # system disk) - by rewriting the recorded expected mount point to
    # something it will never live-match, same idiom this suite
    # already uses elsewhere to simulate an environment change
    # (testLocateWorksWithoutLocateInstalled appends an override rather
    # than physically uninstalling locate).
    l_home="${SHUNIT_TMPDIR}/mountmismatchhome"
    l_checkout="${SHUNIT_TMPDIR}/mountmismatchcheckout"
    mkdir -p "${l_checkout}"
    cp -R "${BMU_BIN_SRC}/." "${l_checkout}"

    "${l_checkout}/backmeup.install.sh" \
        --sync-dir="${l_home}/sync" --backup-dir="${l_home}/sync-BP" \
        --index-dir="${l_home}/sync/.locate.dir" --install-dir="${l_home}/usr/bmu" \
        < /dev/null > "${SHUNIT_TMPDIR}/mountmismatch-install.log" 2>&1
    assertEquals "install failed, see mountmismatch-install.log" 0 $?

    l_setup="${l_home}/usr/bmu/bin/backmeup.setup.sh"
    echo 'BMU_DIRRSYNC_MOUNT="/nonexistent-bmu-test-mount"' >> "${l_setup}"

    l_src="${l_home}/src/mountbadproj"
    mkdir -p "${l_src}"
    echo "should not arrive" > "${l_src}/blocked.txt"
    "${l_home}/usr/bmu/bin/backmeup.sh" "${l_src}" \
        > "${SHUNIT_TMPDIR}/mountmismatch-run.log" 2>&1
    assertEquals "a mount mismatch must refuse to run" 1 $?
    grep -q "refusing to run rather than silently writing" \
        "${SHUNIT_TMPDIR}/mountmismatch-run.log"
    assertTrue "no clear mount-mismatch error message" $?
    assertFalse "blocked.txt must not have reached the mirror on the wrong filesystem" \
        "[ -e '${l_home}/sync/mountbadproj' ]"
}

testBackupStillRunsWithoutMountCheckConfigured() {
    # An install that predates this check (its backmeup.setup.sh simply
    # never mentions BMU_DIRRSYNC_MOUNT/BMU_DIRBACKUPS_MOUNT at all, the
    # same as every real install generated before this feature existed)
    # must keep working exactly as before - the guard is opt-in via a
    # reconfigure, not retroactively enforced.
    l_home="${SHUNIT_TMPDIR}/nomountcheckhome"
    l_checkout="${SHUNIT_TMPDIR}/nomountcheckcheckout"
    mkdir -p "${l_checkout}"
    cp -R "${BMU_BIN_SRC}/." "${l_checkout}"

    "${l_checkout}/backmeup.install.sh" \
        --sync-dir="${l_home}/sync" --backup-dir="${l_home}/sync-BP" \
        --index-dir="${l_home}/sync/.locate.dir" --install-dir="${l_home}/usr/bmu" \
        < /dev/null > "${SHUNIT_TMPDIR}/nomountcheck-install.log" 2>&1
    assertEquals "install failed, see nomountcheck-install.log" 0 $?

    l_setup="${l_home}/usr/bmu/bin/backmeup.setup.sh"
    l_oldsetup="${SHUNIT_TMPDIR}/nomountcheck-oldstyle-setup.sh"
    grep -v '^BMU_DIR\(RSYNC\|BACKUPS\)_MOUNT=' "${l_setup}" > "${l_oldsetup}"
    cp "${l_oldsetup}" "${l_setup}"

    l_src="${l_home}/src/nomountcheckproj"
    mkdir -p "${l_src}"
    echo "fine" > "${l_src}/fine.txt"
    "${l_home}/usr/bmu/bin/backmeup.sh" "${l_src}" \
        > "${SHUNIT_TMPDIR}/nomountcheck-run.log" 2>&1
    assertEquals "a pre-upgrade install without these vars must still run, see nomountcheck-run.log" \
        0 $?
    assertTrue "fine.txt did not reach the mirror" \
        "[ -f '${l_home}/sync/nomountcheckproj/fine.txt' ]"
}

testBackupWarnsWhenMountCheckNotConfigured() {
    # Companion to testBackupStillRunsWithoutMountCheckConfigured above:
    # the two guarantees are "the run still succeeds" (there, exit 0 +
    # mirror populated) AND "the user is told the guard is off" (here).
    # Without this warning the pre-#104 install silently gets no mount
    # protection and never knows - that's exactly OPEN_ISSUES #3. Must
    # NOT change exit code: existing cron jobs stay working.
    l_home="${SHUNIT_TMPDIR}/mountwarnhome"
    l_checkout="${SHUNIT_TMPDIR}/mountwarncheckout"
    mkdir -p "${l_checkout}"
    cp -R "${BMU_BIN_SRC}/." "${l_checkout}"

    "${l_checkout}/backmeup.install.sh" \
        --sync-dir="${l_home}/sync" --backup-dir="${l_home}/sync-BP" \
        --index-dir="${l_home}/sync/.locate.dir" --install-dir="${l_home}/usr/bmu" \
        < /dev/null > "${SHUNIT_TMPDIR}/mountwarn-install.log" 2>&1
    assertEquals "install failed, see mountwarn-install.log" 0 $?

    l_setup="${l_home}/usr/bmu/bin/backmeup.setup.sh"
    l_oldsetup="${SHUNIT_TMPDIR}/mountwarn-oldstyle-setup.sh"
    grep -v '^BMU_DIR\(RSYNC\|BACKUPS\)_MOUNT=' "${l_setup}" > "${l_oldsetup}"
    cp "${l_oldsetup}" "${l_setup}"

    l_src="${l_home}/src/mountwarnproj"
    mkdir -p "${l_src}"
    echo "fine" > "${l_src}/fine.txt"
    "${l_home}/usr/bmu/bin/backmeup.sh" "${l_src}" \
        > "${SHUNIT_TMPDIR}/mountwarn-run.log" 2>&1
    assertEquals "warning must not change the exit code - cron jobs stay green" \
        0 $?
    grep -q "WARNING.*mount check" "${SHUNIT_TMPDIR}/mountwarn-run.log"
    assertTrue "backup should warn about the disabled mount check" $?
    grep -q "configure.sh" "${SHUNIT_TMPDIR}/mountwarn-run.log"
    assertTrue "warning should point at backmeup.configure.sh for the fix" $?
    assertTrue "fine.txt did not reach the mirror (warning must not block the backup)" \
        "[ -f '${l_home}/sync/mountwarnproj/fine.txt' ]"
}

testReplicateWarnsWhenMountCheckNotConfigured() {
    # Mirrors Issue #3's reasoning but for replicate.sh: #180 and #181
    # introduced the same silent-skip-when-empty behavior on
    # BMU_DIRRSYNC_MOUNT / BMU_DIRBACKUPS_MOUNT (source side, all
    # backends) and on BMU_REPLICATE_REMOTE_SYNC_MOUNT /
    # _BACKUPS_MOUNT (target side, local backend only). Any install
    # predating those captures gets no protection; replicate.sh must
    # say so. Exit code unchanged - replication still runs.
    l_home="${SHUNIT_TMPDIR}/replmountwarnhome"
    l_checkout="${SHUNIT_TMPDIR}/replmountwarncheckout"
    mkdir -p "${l_checkout}"
    cp -R "${BMU_BIN_SRC}/." "${l_checkout}"

    l_sync_dst="${l_home}/cloud/SYNC"
    l_bkup_dst="${l_home}/cloud/BackUp"
    mkdir -p "${l_sync_dst}" "${l_bkup_dst}"

    "${l_checkout}/backmeup.install.sh" \
        --sync-dir="${l_home}/sync" --backup-dir="${l_home}/sync-BP" \
        --index-dir="${l_home}/sync/.locate.dir" --install-dir="${l_home}/usr/bmu" \
        --replicate-backend=local \
        --replicate-remote-sync="${l_sync_dst}" \
        --replicate-remote-backups="${l_bkup_dst}" \
        < /dev/null > "${SHUNIT_TMPDIR}/replmountwarn-install.log" 2>&1
    assertEquals "install failed, see replmountwarn-install.log" 0 $?

    l_setup="${l_home}/usr/bmu/bin/backmeup.setup.sh"
    l_oldsetup="${SHUNIT_TMPDIR}/replmountwarn-oldstyle-setup.sh"
    grep -v '^BMU_DIR\(RSYNC\|BACKUPS\)_MOUNT=\|^BMU_REPLICATE_REMOTE_\(SYNC\|BACKUPS\)_MOUNT=' \
        "${l_setup}" > "${l_oldsetup}"
    cp "${l_oldsetup}" "${l_setup}"

    "${l_home}/usr/bmu/bin/backmeup.replicate.sh" \
        > "${SHUNIT_TMPDIR}/replmountwarn-run.log" 2>&1
    assertEquals "warning must not change replicate.sh's exit code" 0 $?
    grep -q "WARNING.*mount check" "${SHUNIT_TMPDIR}/replmountwarn-run.log"
    assertTrue "replicate should warn about the disabled mount check" $?
    grep -q "configure.sh" "${SHUNIT_TMPDIR}/replmountwarn-run.log"
    assertTrue "warning should point at backmeup.configure.sh for the fix" $?
}

#
# non-interactive replication flags (--replicate-backend= etc, a GUI's
# own way to configure/clear either backend without a terminal)
# ---------------------------------------------------------------------

testConfigureNonInteractiveRcloneReplicationSucceeds() {
    if ! command -v rclone > /dev/null 2>&1; then
        startSkipping
    fi
    l_home="${SHUNIT_TMPDIR}/rcloneflaghome"
    l_checkout="${SHUNIT_TMPDIR}/rcloneflagcheckout"
    mkdir -p "${l_checkout}"
    cp -R "${BMU_BIN_SRC}/." "${l_checkout}"

    "${l_checkout}/backmeup.install.sh" \
        --sync-dir="${l_home}/sync" --backup-dir="${l_home}/sync-BP" \
        --index-dir="${l_home}/sync/.locate.dir" --install-dir="${l_home}/usr/bmu" \
        --replicate-backend=rclone --replicate-remote-sync=remote:a \
        --replicate-remote-backups=remote:b \
        < /dev/null > "${SHUNIT_TMPDIR}/rcloneflag-install.log" 2>&1
    assertEquals "install failed, see rcloneflag-install.log" 0 $?

    l_setup="${l_home}/usr/bmu/bin/backmeup.setup.sh"
    grep -q 'BMU_REPLICATE_BACKEND="rclone"' "${l_setup}"
    assertTrue "backend not persisted" $?
    grep -q 'BMU_REPLICATE_REMOTE_SYNC="remote:a"' "${l_setup}"
    assertTrue "remote sync not persisted" $?
    grep -q 'BMU_REPLICATE_REMOTE_BACKUPS="remote:b"' "${l_setup}"
    assertTrue "remote backups not persisted" $?
    grep -q 'BMU_REPLICATE_PROTON_BIN=""' "${l_setup}"
    assertTrue "rclone flag run leaked a proton value" $?
}

testConfigureNonInteractivePcloudReplicationPersistsBackendDistinctly() {
    # pcloud is a sibling of the rclone backend at the shell layer:
    # same binary, same sync semantics, same remote-path flags - but
    # BMU_REPLICATE_BACKEND must round-trip as "pcloud" (not "rclone")
    # so the GUI can tell which editor shape to re-open on reload.
    # Regression here would make a saved pcloud install look like
    # rclone to the GUI and offer the generic Google-Drive-scoped
    # Browse button on a pcloud-configured source.
    if ! command -v rclone > /dev/null 2>&1; then
        startSkipping
    fi
    l_home="${SHUNIT_TMPDIR}/pcloudflaghome"
    l_checkout="${SHUNIT_TMPDIR}/pcloudflagcheckout"
    mkdir -p "${l_checkout}"
    cp -R "${BMU_BIN_SRC}/." "${l_checkout}"

    "${l_checkout}/backmeup.install.sh" \
        --sync-dir="${l_home}/sync" --backup-dir="${l_home}/sync-BP" \
        --index-dir="${l_home}/sync/.locate.dir" --install-dir="${l_home}/usr/bmu" \
        --replicate-backend=pcloud \
        --replicate-remote-sync=mypcloud:bmug2/SYNC \
        --replicate-remote-backups=mypcloud:bmug2/HISTORY \
        < /dev/null > "${SHUNIT_TMPDIR}/pcloudflag-install.log" 2>&1
    assertEquals "install failed, see pcloudflag-install.log" 0 $?

    l_setup="${l_home}/usr/bmu/bin/backmeup.setup.sh"
    grep -q 'BMU_REPLICATE_BACKEND="pcloud"' "${l_setup}"
    assertTrue "pcloud backend not persisted as its own value" $?
    grep -q 'BMU_REPLICATE_BACKEND="rclone"' "${l_setup}"
    assertFalse "pcloud setup must not persist as rclone" $?
    grep -q 'BMU_REPLICATE_REMOTE_SYNC="mypcloud:bmug2/SYNC"' "${l_setup}"
    assertTrue "remote sync not persisted" $?
    grep -q 'BMU_REPLICATE_REMOTE_BACKUPS="mypcloud:bmug2/HISTORY"' "${l_setup}"
    assertTrue "remote backups not persisted" $?
    # pcloud uses rclone under the hood, so the replicate command must
    # dispatch to rclone - not left blank, not proton.
    grep -q 'BMU_CMDREPLICATE=".*rclone sync"' "${l_setup}"
    assertTrue "pcloud backend must still dispatch to rclone sync" $?
}

testConfigureNonInteractiveProtonReplicationDefaultsRemote() {
    l_home="${SHUNIT_TMPDIR}/protonflaghome"
    l_checkout="${SHUNIT_TMPDIR}/protonflagcheckout"
    l_fakepath="${SHUNIT_TMPDIR}/protonflag-fakepath"
    mkdir -p "${l_checkout}" "${l_fakepath}"
    cp -R "${BMU_BIN_SRC}/." "${l_checkout}"
    cp "${TESTS_PATH}/fake-proton-drive.sh" "${l_fakepath}/proton-drive"
    chmod +x "${l_fakepath}/proton-drive"

    PATH="${l_fakepath}:${PATH}" "${l_checkout}/backmeup.install.sh" \
        --sync-dir="${l_home}/sync" --backup-dir="${l_home}/sync-BP" \
        --index-dir="${l_home}/sync/.locate.dir" --install-dir="${l_home}/usr/bmu" \
        --replicate-backend=proton \
        < /dev/null > "${SHUNIT_TMPDIR}/protonflag-install.log" 2>&1
    assertEquals "install failed, see protonflag-install.log" 0 $?

    l_setup="${l_home}/usr/bmu/bin/backmeup.setup.sh"
    grep -q 'BMU_REPLICATE_BACKEND="proton"' "${l_setup}"
    assertTrue "backend not persisted" $?
    grep -q "BMU_REPLICATE_PROTON_REMOTE=\"/bmug2/`hostname -s 2>/dev/null`\"" "${l_setup}"
    assertTrue "default remote path was not persisted" $?
}

testConfigureNonInteractiveReplicateBackendInvalidValueErrors() {
    # Directory flags included so this is fully non-interactive
    # regardless of what's on the host filesystem - without them, a
    # bare `< /dev/null` run falls through to the (now-skipped-looking)
    # directory prompts, and EOF there only "succeeds" by accident on a
    # machine that happens to already have a real install at the
    # suggested default path (confirmed: this genuinely passed on a dev
    # machine with prior real usage, then failed in CI for an unrelated
    # "directory does not exist" reason before ever reaching this
    # check) - a real bug in this test, not in configure.sh itself.
    l_home="${SHUNIT_TMPDIR}/badbackendhome"
    l_checkout="${SHUNIT_TMPDIR}/badbackendcheckout"
    mkdir -p "${l_checkout}"
    cp -R "${BMU_BIN_SRC}/." "${l_checkout}"

    "${l_checkout}/backmeup.configure.sh" \
        --sync-dir="${l_home}/sync" --backup-dir="${l_home}/sync-BP" \
        --index-dir="${l_home}/sync/.locate.dir" --install-dir="${l_home}/usr/bmu" \
        --replicate-backend=bogus \
        < /dev/null > "${SHUNIT_TMPDIR}/badbackend.log" 2>&1
    assertEquals "must reject an unrecognized --replicate-backend= value" 1 $?
    # Looser than the earlier "must be rclone, proton" to stay robust
    # against the valid-values list growing (pcloud got added between
    # rclone and proton) - the regression this guards is "silent
    # accept of an unknown value", which the exit code already catches
    # above, not the exact punctuation of the error string.
    grep -q "must be rclone" "${SHUNIT_TMPDIR}/badbackend.log"
    assertTrue "no clear message rejecting the invalid backend value" $?
}

testConfigureNonInteractiveReplicateRcloneMissingCompanionFlagErrors() {
    if ! command -v rclone > /dev/null 2>&1; then
        startSkipping
    fi
    # Same fully-non-interactive reasoning as the test above.
    l_home="${SHUNIT_TMPDIR}/missingcompanionhome"
    l_checkout="${SHUNIT_TMPDIR}/missingcompanioncheckout"
    mkdir -p "${l_checkout}"
    cp -R "${BMU_BIN_SRC}/." "${l_checkout}"

    "${l_checkout}/backmeup.configure.sh" \
        --sync-dir="${l_home}/sync" --backup-dir="${l_home}/sync-BP" \
        --index-dir="${l_home}/sync/.locate.dir" --install-dir="${l_home}/usr/bmu" \
        --replicate-backend=rclone \
        --replicate-remote-sync=remote:a \
        < /dev/null > "${SHUNIT_TMPDIR}/missingcompanion.log" 2>&1
    assertEquals "must reject rclone backend missing --replicate-remote-backups=" 1 $?
    grep -q "requires both" "${SHUNIT_TMPDIR}/missingcompanion.log"
    assertTrue "no clear message about the missing companion flag" $?
}

testConfigureNonInteractiveReplicateNoneClearsReplication() {
    l_home="${SHUNIT_TMPDIR}/clearreplicationhome"
    l_checkout="${SHUNIT_TMPDIR}/clearreplicationcheckout"
    l_fakepath="${SHUNIT_TMPDIR}/clearreplication-fakepath"
    mkdir -p "${l_checkout}" "${l_fakepath}"
    cp -R "${BMU_BIN_SRC}/." "${l_checkout}"
    cp "${TESTS_PATH}/fake-proton-drive.sh" "${l_fakepath}/proton-drive"
    chmod +x "${l_fakepath}/proton-drive"

    PATH="${l_fakepath}:${PATH}" "${l_checkout}/backmeup.install.sh" \
        --sync-dir="${l_home}/sync" --backup-dir="${l_home}/sync-BP" \
        --index-dir="${l_home}/sync/.locate.dir" --install-dir="${l_home}/usr/bmu" \
        --replicate-backend=proton --replicate-proton-remote=/bmug2/first \
        < /dev/null > "${SHUNIT_TMPDIR}/clearreplication-install.log" 2>&1
    assertEquals "initial install failed, see clearreplication-install.log" 0 $?

    l_setup="${l_home}/usr/bmu/bin/backmeup.setup.sh"
    grep -q 'BMU_REPLICATE_BACKEND="proton"' "${l_setup}"
    assertTrue "proton was not configured by the initial install" $?

    PATH="${l_fakepath}:${PATH}" "${l_home}/usr/bmu/bin/backmeup.configure.sh" \
        --replicate-backend=none \
        < /dev/null > "${SHUNIT_TMPDIR}/clearreplication-reconfigure.log" 2>&1
    assertEquals "reconfigure with none failed, see clearreplication-reconfigure.log" 0 $?

    grep -q 'BMU_REPLICATE_BACKEND=""' "${l_setup}"
    assertTrue "backend was not cleared" $?
    grep -q 'BMU_REPLICATE_PROTON_BIN=""' "${l_setup}"
    assertTrue "proton bin was not cleared" $?
    grep -q 'BMU_REPLICATE_PROTON_REMOTE=""' "${l_setup}"
    assertTrue "proton remote was not cleared" $?
    grep -q "BMU_DIRRSYNC=\"${l_home}/sync\"" "${l_setup}"
    assertTrue "unrelated settings were disturbed by the replicate-only reconfigure" $?
}

testConfigureNonInteractiveDirFlagsStillSkipReplicationWithoutReplicateFlag() {
    # Backward-compat regression guard: a directory-flagged run with NO
    # --replicate-backend= must behave exactly as it did before this
    # flag existed - replication is skipped entirely, not silently
    # enabled. This is install.rs's own existing install_new call shape.
    l_home="${SHUNIT_TMPDIR}/dirflagsonlyhome"
    l_checkout="${SHUNIT_TMPDIR}/dirflagsonlycheckout"
    mkdir -p "${l_checkout}"
    cp -R "${BMU_BIN_SRC}/." "${l_checkout}"

    "${l_checkout}/backmeup.install.sh" \
        --sync-dir="${l_home}/sync" --backup-dir="${l_home}/sync-BP" \
        --index-dir="${l_home}/sync/.locate.dir" --install-dir="${l_home}/usr/bmu" \
        < /dev/null > "${SHUNIT_TMPDIR}/dirflagsonly-install.log" 2>&1
    assertEquals "install failed, see dirflagsonly-install.log" 0 $?

    grep -q "skipping optional replication setup" "${SHUNIT_TMPDIR}/dirflagsonly-install.log"
    assertTrue "directory-only flags did not skip replication as before" $?
    grep -q 'BMU_REPLICATE_BACKEND=""' "${l_home}/usr/bmu/bin/backmeup.setup.sh"
    assertTrue "replication was unexpectedly configured" $?
}

testConfigureReplicateFlagAloneStillPromptsForDirectories() {
    # The GUI's real use case: reconfigure replication only, via flags,
    # on an install whose directories are untouched - proves the two
    # flag groups are gated independently (replication flag alone must
    # NOT also suppress the directory prompts, the way a directory flag
    # alone suppresses replication prompting above).
    l_home="${SHUNIT_TMPDIR}/replicateflagalonehome"
    l_checkout="${SHUNIT_TMPDIR}/replicateflagalonecheckout"
    l_fakepath="${SHUNIT_TMPDIR}/replicateflagalone-fakepath"
    mkdir -p "${l_checkout}" "${l_fakepath}"
    cp -R "${BMU_BIN_SRC}/." "${l_checkout}"
    cp "${TESTS_PATH}/fake-proton-drive.sh" "${l_fakepath}/proton-drive"
    chmod +x "${l_fakepath}/proton-drive"

    printf '\ny\n\ny\n\ny\n\ny\n' | \
        PATH="${l_fakepath}:${PATH}" HOME="${l_home}" "${l_checkout}/backmeup.install.sh" \
        --replicate-backend=proton --replicate-proton-remote=/bmug2/alone \
        > "${SHUNIT_TMPDIR}/replicateflagalone-install.log" 2>&1
    assertEquals "install failed, see replicateflagalone-install.log" 0 $?

    l_setup="${l_home}/usr/bmu/bin/backmeup.setup.sh"
    grep -q 'BMU_REPLICATE_BACKEND="proton"' "${l_setup}"
    assertTrue "replication was not configured" $?
    grep -q 'BMU_REPLICATE_PROTON_REMOTE="/bmug2/alone"' "${l_setup}"
    assertTrue "proton remote was not persisted" $?
    grep -q 'BMU_DIRRSYNC=' "${l_setup}"
    assertTrue "directory prompts were not answered interactively" $?
}

testConfigureDirFlagsOnlyReconfigurePreservesExistingReplication() {
    # The real bug this guards: a non-interactive reconfigure (directory
    # flags only, no --replicate-backend= - exactly install.rs's own
    # install_new/apply_update call shape) used to silently wipe an
    # already-configured backend back to empty. Verified live before
    # fixing: configure proton, re-run with only directory flags, the
    # whole backend vanished.
    l_home="${SHUNIT_TMPDIR}/preservereplicationhome"
    l_checkout="${SHUNIT_TMPDIR}/preservereplicationcheckout"
    l_fakepath="${SHUNIT_TMPDIR}/preservereplication-fakepath"
    mkdir -p "${l_checkout}" "${l_fakepath}"
    cp -R "${BMU_BIN_SRC}/." "${l_checkout}"
    cp "${TESTS_PATH}/fake-proton-drive.sh" "${l_fakepath}/proton-drive"
    chmod +x "${l_fakepath}/proton-drive"

    PATH="${l_fakepath}:${PATH}" "${l_checkout}/backmeup.install.sh" \
        --sync-dir="${l_home}/sync" --backup-dir="${l_home}/sync-BP" \
        --index-dir="${l_home}/sync/.locate.dir" --install-dir="${l_home}/usr/bmu" \
        --replicate-backend=proton --replicate-proton-remote=/bmug2/kept \
        < /dev/null > "${SHUNIT_TMPDIR}/preservereplication-install.log" 2>&1
    assertEquals "initial install failed, see preservereplication-install.log" 0 $?

    l_setup="${l_home}/usr/bmu/bin/backmeup.setup.sh"
    grep -q 'BMU_REPLICATE_BACKEND="proton"' "${l_setup}"
    assertTrue "proton was not configured by the initial install" $?

    # Re-run with ONLY the four directory flags - no --replicate-backend=
    # at all - the exact shape install.rs's install_new/apply_update uses.
    PATH="${l_fakepath}:${PATH}" "${l_checkout}/backmeup.install.sh" \
        --sync-dir="${l_home}/sync" --backup-dir="${l_home}/sync-BP" \
        --index-dir="${l_home}/sync/.locate.dir" --install-dir="${l_home}/usr/bmu" \
        < /dev/null > "${SHUNIT_TMPDIR}/preservereplication-reinstall.log" 2>&1
    assertEquals "directory-flags-only reinstall failed, see preservereplication-reinstall.log" 0 $?

    grep -q 'BMU_REPLICATE_BACKEND="proton"' "${l_setup}"
    assertTrue "proton replication was wiped by a directory-flags-only reconfigure" $?
    grep -q 'BMU_REPLICATE_PROTON_REMOTE="/bmug2/kept"' "${l_setup}"
    assertTrue "proton remote was wiped by a directory-flags-only reconfigure" $?
}

testConfigureReplicateFlagSwitchClearsPreviousBackend() {
    if ! command -v rclone > /dev/null 2>&1; then
        startSkipping
    fi
    l_home="${SHUNIT_TMPDIR}/switchbackendhome"
    l_checkout="${SHUNIT_TMPDIR}/switchbackendcheckout"
    l_fakepath="${SHUNIT_TMPDIR}/switchbackend-fakepath"
    mkdir -p "${l_checkout}" "${l_fakepath}"
    cp -R "${BMU_BIN_SRC}/." "${l_checkout}"
    cp "${TESTS_PATH}/fake-proton-drive.sh" "${l_fakepath}/proton-drive"
    chmod +x "${l_fakepath}/proton-drive"

    PATH="${l_fakepath}:${PATH}" "${l_checkout}/backmeup.install.sh" \
        --sync-dir="${l_home}/sync" --backup-dir="${l_home}/sync-BP" \
        --index-dir="${l_home}/sync/.locate.dir" --install-dir="${l_home}/usr/bmu" \
        --replicate-backend=rclone --replicate-remote-sync=remote:a \
        --replicate-remote-backups=remote:b \
        < /dev/null > "${SHUNIT_TMPDIR}/switchbackend-install.log" 2>&1
    assertEquals "initial rclone install failed, see switchbackend-install.log" 0 $?

    l_setup="${l_home}/usr/bmu/bin/backmeup.setup.sh"
    grep -q 'BMU_REPLICATE_BACKEND="rclone"' "${l_setup}"
    assertTrue "rclone was not configured by the initial install" $?

    PATH="${l_fakepath}:${PATH}" "${l_home}/usr/bmu/bin/backmeup.configure.sh" \
        --replicate-backend=proton \
        < /dev/null > "${SHUNIT_TMPDIR}/switchbackend-reconfigure.log" 2>&1
    assertEquals "switch to proton failed, see switchbackend-reconfigure.log" 0 $?

    grep -q 'BMU_REPLICATE_BACKEND="proton"' "${l_setup}"
    assertTrue "backend did not switch to proton" $?
    grep -q 'BMU_CMDREPLICATE=""' "${l_setup}"
    assertTrue "switching to proton left a stale rclone BMU_CMDREPLICATE value" $?
    grep -q 'BMU_REPLICATE_REMOTE_SYNC=""' "${l_setup}"
    assertTrue "switching to proton left a stale rclone remote-sync value" $?
    grep -q 'BMU_REPLICATE_REMOTE_BACKUPS=""' "${l_setup}"
    assertTrue "switching to proton left a stale rclone remote-backups value" $?
}

testConfigureNonInteractiveLocalReplicationSucceeds() {
    l_home="${SHUNIT_TMPDIR}/localflaghome"
    l_checkout="${SHUNIT_TMPDIR}/localflagcheckout"
    mkdir -p "${l_checkout}"
    cp -R "${BMU_BIN_SRC}/." "${l_checkout}"

    "${l_checkout}/backmeup.install.sh" \
        --sync-dir="${l_home}/sync" --backup-dir="${l_home}/sync-BP" \
        --index-dir="${l_home}/sync/.locate.dir" --install-dir="${l_home}/usr/bmu" \
        --replicate-backend=local \
        --replicate-remote-sync="${l_home}/cloud/SYNC" \
        --replicate-remote-backups="${l_home}/cloud/BackUp" \
        < /dev/null > "${SHUNIT_TMPDIR}/localflag-install.log" 2>&1
    assertEquals "install failed, see localflag-install.log" 0 $?

    l_setup="${l_home}/usr/bmu/bin/backmeup.setup.sh"
    grep -q 'BMU_REPLICATE_BACKEND="local"' "${l_setup}"
    assertTrue "backend not persisted as local" $?
    grep -q "BMU_REPLICATE_REMOTE_SYNC=\"${l_home}/cloud/SYNC\"" "${l_setup}"
    assertTrue "local sync path not persisted" $?
    grep -q "BMU_REPLICATE_REMOTE_BACKUPS=\"${l_home}/cloud/BackUp\"" "${l_setup}"
    assertTrue "local backups path not persisted" $?
    grep -q 'BMU_REPLICATE_PROTON_BIN=""' "${l_setup}"
    assertTrue "local flag run leaked a proton bin value" $?
    grep -q 'BMU_REPLICATE_PROTON_REMOTE=""' "${l_setup}"
    assertTrue "local flag run leaked a proton remote value" $?
    # rsync -a --delete is the command for the local backend (no rclone)
    grep -q 'BMU_CMDREPLICATE=' "${l_setup}"
    assertTrue "BMU_CMDREPLICATE not persisted" $?
    # must contain rsync and -a
    l_cmdreplicate=`grep '^BMU_CMDREPLICATE=' "${l_setup}" | sed 's/^BMU_CMDREPLICATE="//' | sed 's/"$//'`
    echo "${l_cmdreplicate}" | grep -q ' -a'
    assertTrue "local backend command should use rsync -a flags" $?
}

testConfigureNonInteractiveLocalReplicationMissingCompanionFlagErrors() {
    l_home="${SHUNIT_TMPDIR}/localmissingcompanionhome"
    l_checkout="${SHUNIT_TMPDIR}/localmissingcompanioncheckout"
    mkdir -p "${l_checkout}"
    cp -R "${BMU_BIN_SRC}/." "${l_checkout}"

    "${l_checkout}/backmeup.configure.sh" \
        --sync-dir="${l_home}/sync" --backup-dir="${l_home}/sync-BP" \
        --index-dir="${l_home}/sync/.locate.dir" --install-dir="${l_home}/usr/bmu" \
        --replicate-backend=local \
        --replicate-remote-sync="${l_home}/cloud/SYNC" \
        < /dev/null > "${SHUNIT_TMPDIR}/localmissingcompanion.log" 2>&1
    assertEquals "must reject local backend missing --replicate-remote-backups=" 1 $?
    grep -q "requires both" "${SHUNIT_TMPDIR}/localmissingcompanion.log"
    assertTrue "no clear message about the missing companion flag" $?
}

testConfigureNonInteractiveReplicateBackendInvalidValueIncludesLocal() {
    # Regression guard: the updated error message now lists "local" as a
    # valid option alongside rclone, proton, and none.
    l_home="${SHUNIT_TMPDIR}/badbackendlocalhome"
    l_checkout="${SHUNIT_TMPDIR}/badbackendlocalcheckout"
    mkdir -p "${l_checkout}"
    cp -R "${BMU_BIN_SRC}/." "${l_checkout}"

    "${l_checkout}/backmeup.configure.sh" \
        --sync-dir="${l_home}/sync" --backup-dir="${l_home}/sync-BP" \
        --index-dir="${l_home}/sync/.locate.dir" --install-dir="${l_home}/usr/bmu" \
        --replicate-backend=bogus2 \
        < /dev/null > "${SHUNIT_TMPDIR}/badbackendlocal.log" 2>&1
    assertEquals "must reject an unrecognized --replicate-backend= value" 1 $?
    grep -q "local" "${SHUNIT_TMPDIR}/badbackendlocal.log"
    assertTrue "error message does not mention 'local' as a valid option" $?
}

testReplicateShUsesPlainRsyncForLocalBackend() {
    # The local backend uses rsync -a --delete as BMU_CMDREPLICATE and
    # must not pass rclone-specific flags (--stats, --fast-list) to it.
    l_home="${SHUNIT_TMPDIR}/localreplicatehome"
    l_checkout="${SHUNIT_TMPDIR}/localreplicatecheckout"
    l_fakersync="${SHUNIT_TMPDIR}/localreplicate-fakersync"
    mkdir -p "${l_checkout}" "${l_fakersync}"
    cp -R "${BMU_BIN_SRC}/." "${l_checkout}"

    # a fake rsync that logs its args so we can check them
    l_rsync_log="${SHUNIT_TMPDIR}/localreplicate-rsync.log"
    printf '#!/bin/sh\necho "$@" >> "%s"\n' "${l_rsync_log}" > "${l_fakersync}/rsync"
    chmod +x "${l_fakersync}/rsync"

    l_sync_dst="${l_home}/cloud/SYNC"
    l_bkup_dst="${l_home}/cloud/BackUp"
    mkdir -p "${l_home}/sync/testproj" "${l_home}/sync-BP/testproj" \
             "${l_sync_dst}" "${l_bkup_dst}"
    echo "data" > "${l_home}/sync/testproj/file.txt"

    # configure with local backend, injecting the fake rsync so it gets
    # detected and written into the generated setup file
    PATH="${l_fakersync}:${PATH}" "${l_checkout}/backmeup.install.sh" \
        --sync-dir="${l_home}/sync" --backup-dir="${l_home}/sync-BP" \
        --index-dir="${l_home}/sync/.locate.dir" --install-dir="${l_home}/usr/bmu" \
        --replicate-backend=local \
        --replicate-remote-sync="${l_sync_dst}" \
        --replicate-remote-backups="${l_bkup_dst}" \
        < /dev/null > "${SHUNIT_TMPDIR}/localreplicate-install.log" 2>&1
    assertEquals "install failed, see localreplicate-install.log" 0 $?

    PATH="${l_fakersync}:${PATH}" "${l_home}/usr/bmu/bin/backmeup.replicate.sh" \
        > "${SHUNIT_TMPDIR}/localreplicate-run.log" 2>&1
    assertEquals "replicate.sh must succeed with local backend, see localreplicate-run.log" 0 $?

    # rclone-specific flags must NOT appear in the rsync invocations
    assertFalse "--stats flag must not be passed to rsync for local backend" \
        "grep -q -- '--stats' '${l_rsync_log}'"
    assertFalse "--fast-list flag must not be passed to rsync for local backend" \
        "grep -q -- '--fast-list' '${l_rsync_log}'"
    # trailing slash on source: rsync mirrors contents rather than nesting
    grep -q "${l_home}/sync/" "${l_rsync_log}"
    assertTrue "sync source should have a trailing slash for rsync content mirroring" $?
    grep -q "${l_home}/sync-BP/" "${l_rsync_log}"
    assertTrue "backups source should have a trailing slash for rsync content mirroring" $?
}

testConfigureDecliningInteractivelyPreservesExistingReplication() {
    if ! command -v rclone > /dev/null 2>&1; then
        startSkipping
    fi
    l_home="${SHUNIT_TMPDIR}/declinepreservehome"
    l_checkout1="${SHUNIT_TMPDIR}/declinepreservecheckout1"
    l_checkout2="${SHUNIT_TMPDIR}/declinepreservecheckout2"
    mkdir -p "${l_home}" "${l_checkout1}" "${l_checkout2}"
    cp -R "${BMU_BIN_SRC}/." "${l_checkout1}"
    cp -R "${BMU_BIN_SRC}/." "${l_checkout2}"

    l_bmu_backend_answer=""
    if command -v proton-drive > /dev/null 2>&1; then
        l_bmu_backend_answer="1\n"
    fi
    printf "\ny\n\ny\n\ny\n\ny\ny\n${l_bmu_backend_answer}remote:bucket/sync\nremote:bucket/sync-BP\n" | \
        HOME="${l_home}" "${l_checkout1}/backmeup.install.sh" \
        > "${SHUNIT_TMPDIR}/declinepreserve-install1.log" 2>&1
    assertEquals "first install failed, see declinepreserve-install1.log" 0 $?

    l_setup="${l_home}/usr/bmu/bin/backmeup.setup.sh"
    grep -q 'BMU_REPLICATE_BACKEND="rclone"' "${l_setup}"
    assertTrue "rclone was not configured by the first install" $?

    # Reinstall over the same (now-existing) install: every directory
    # prompt accepts its now-real default (matches
    # testReinstallAtDefaultLocationPreservesExistingSettings's own
    # proven '\n\n\n\n' shape), then decline the replication prompt.
    printf '\n\n\n\nn\n' | \
        HOME="${l_home}" "${l_checkout2}/backmeup.install.sh" \
        > "${SHUNIT_TMPDIR}/declinepreserve-install2.log" 2>&1
    assertEquals "reinstall failed, see declinepreserve-install2.log" 0 $?

    grep -q 'BMU_REPLICATE_BACKEND="rclone"' "${l_setup}"
    assertTrue "declining interactively wiped an already-configured backend" $?
    grep -q 'BMU_REPLICATE_REMOTE_SYNC="remote:bucket/sync"' "${l_setup}"
    assertTrue "declining interactively wiped the remote SYNC destination" $?
}

#
# the bmu dispatcher
# ------------------

testBmuDispatcherRoutesSubcommandsViaPath() {
    # The critical test: bmu must work invoked as a bare PATH-found
    # command, from a directory that is NOT its own bin dir - that's
    # the one scenario where a naive dirname-"$0"-only implementation
    # would silently resolve to the wrong location instead of failing
    # loudly, since $0 is just "bmu" with no path component once found
    # via PATH search. Running from inside bindir would let that bug
    # pass by accident.
    l_home="${SHUNIT_TMPDIR}/bmuhome"
    l_checkout="${SHUNIT_TMPDIR}/bmucheckout"
    l_elsewhere="${SHUNIT_TMPDIR}/bmuelsewhere"
    mkdir -p "${l_home}/usr" "${l_checkout}" "${l_elsewhere}"
    cp -R "${BMU_BIN_SRC}/." "${l_checkout}"
    touch "${l_home}/.zshrc"

    SHELL=/bin/zsh
    export SHELL
    printf '\ny\n\ny\n\ny\n\ny\nn\n' | \
        HOME="${l_home}" "${l_checkout}/backmeup.install.sh" > /dev/null 2>&1
    unset SHELL

    l_bindir="${l_home}/usr/bmu/bin"
    assertTrue "bmu was not installed" "[ -x '${l_bindir}/bmu' ]"

    l_src="${l_home}/Documents"
    mkdir -p "${l_src}/sub"
    echo "hello v1" > "${l_src}/file1.txt"
    echo "doomed" > "${l_src}/sub/file2.txt"

    # every call below runs from l_elsewhere, never from l_bindir, and
    # finds bmu purely via PATH
    (
        cd "${l_elsewhere}" || exit 1
        PATH="${l_bindir}:${PATH}"
        export PATH

        bmu --dry-run "${l_src}" > "${SHUNIT_TMPDIR}/bmu-dryrun.log" 2>&1
        echo "dryrun_exit:$?" >> "${SHUNIT_TMPDIR}/bmu-results.log"

        bmu backup "${l_src}" > /dev/null 2>&1
        echo "backup1_exit:$?" >> "${SHUNIT_TMPDIR}/bmu-results.log"

        sleep 1
        echo "hello v2" > "${l_src}/file1.txt"
        rm "${l_src}/sub/file2.txt"
        bmu "${l_src}" > /dev/null 2>&1
        echo "backup2_exit:$?" >> "${SHUNIT_TMPDIR}/bmu-results.log"

        bmu status > "${SHUNIT_TMPDIR}/bmu-status.log" 2>&1
        echo "status_exit:$?" >> "${SHUNIT_TMPDIR}/bmu-results.log"

        bmu updatedb > /dev/null 2>&1
        echo "updatedb_exit:$?" >> "${SHUNIT_TMPDIR}/bmu-results.log"

        bmu locate file2.txt > "${SHUNIT_TMPDIR}/bmu-locate.log" 2>&1
        echo "locate_exit:$?" >> "${SHUNIT_TMPDIR}/bmu-results.log"

        sleep 1
        l_snap=`ls -d "${l_home}/Backups/rsyncBackup-BP/Documents"/B-*/ 2>/dev/null | head -1`
        l_snap=`basename "${l_snap%/}"`
        bmu archive Documents 0 > "${SHUNIT_TMPDIR}/bmu-archive.log" 2>&1
        echo "archive_exit:$?" >> "${SHUNIT_TMPDIR}/bmu-results.log"

        bmu unarchive Documents "${l_snap}" > "${SHUNIT_TMPDIR}/bmu-unarchive.log" 2>&1
        echo "unarchive_exit:$?" >> "${SHUNIT_TMPDIR}/bmu-results.log"

        bmu migrate Documents > "${SHUNIT_TMPDIR}/bmu-migrate.log" 2>&1
        echo "migrate_exit:$?" >> "${SHUNIT_TMPDIR}/bmu-results.log"
    )

    grep -q "^dryrun_exit:0$" "${SHUNIT_TMPDIR}/bmu-results.log"
    assertTrue "bmu --dry-run failed" $?
    grep -q "DRY RUN" "${SHUNIT_TMPDIR}/bmu-dryrun.log"
    assertTrue "bmu --dry-run did not preview" $?

    grep -q "^backup1_exit:0$" "${SHUNIT_TMPDIR}/bmu-results.log"
    assertTrue "bmu backup <dir> (explicit) failed" $?
    grep -q "^backup2_exit:0$" "${SHUNIT_TMPDIR}/bmu-results.log"
    assertTrue "bare bmu <dir> (shorthand) failed" $?
    assertEquals "hello v2" \
        "`cat \"${l_home}/Backups/rsyncBackup/Documents/file1.txt\" 2>/dev/null`"

    grep -q "^status_exit:0$" "${SHUNIT_TMPDIR}/bmu-results.log"
    assertTrue "bmu status failed" $?
    grep -q "^Documents " "${SHUNIT_TMPDIR}/bmu-status.log"
    assertTrue "bmu status does not list Documents" $?

    # updatedb/locate only work when a supported updatedb binary was
    # detected at configure time - same conditional as the journey test.
    if [ -n "${BMU_CMDUPDATEDB}" ]; then
        grep -q "^updatedb_exit:0$" "${SHUNIT_TMPDIR}/bmu-results.log"
        assertTrue "bmu updatedb failed" $?
        grep -q "^locate_exit:0$" "${SHUNIT_TMPDIR}/bmu-results.log"
        assertTrue "bmu locate failed" $?
        grep -q "sub/file2.txt" "${SHUNIT_TMPDIR}/bmu-locate.log"
        assertTrue "bmu locate did not find the deleted file" $?
    fi

    grep -q "^archive_exit:0$" "${SHUNIT_TMPDIR}/bmu-results.log"
    assertTrue "bmu archive failed" $?
    grep -q "archived B-" "${SHUNIT_TMPDIR}/bmu-archive.log"
    assertTrue "bmu archive did not report archiving anything" $?

    grep -q "^unarchive_exit:0$" "${SHUNIT_TMPDIR}/bmu-results.log"
    assertTrue "bmu unarchive failed" $?
    grep -q "restored" "${SHUNIT_TMPDIR}/bmu-unarchive.log"
    assertTrue "bmu unarchive did not report restoring anything" $?

    grep -q "^migrate_exit:1$" "${SHUNIT_TMPDIR}/bmu-results.log"
    assertTrue "bmu migrate on a flat-layout project should refuse" $?
    grep -q "no old-layout nesting found" "${SHUNIT_TMPDIR}/bmu-migrate.log"
    assertTrue "bmu migrate did not explain the refusal" $?
}

testBmuNoArgsShowsUsageAndExitsOne() {
    l_home="${SHUNIT_TMPDIR}/bmunoargshome"
    l_checkout="${SHUNIT_TMPDIR}/bmunoargscheckout"
    mkdir -p "${l_home}/usr" "${l_checkout}"
    cp -R "${BMU_BIN_SRC}/." "${l_checkout}"
    touch "${l_home}/.zshrc"

    SHELL=/bin/zsh
    export SHELL
    printf '\ny\n\ny\n\ny\n\ny\nn\n' | \
        HOME="${l_home}" "${l_checkout}/backmeup.install.sh" > /dev/null 2>&1
    unset SHELL

    l_bindir="${l_home}/usr/bmu/bin"
    "${l_bindir}/bmu" > "${SHUNIT_TMPDIR}/bmu-noargs.log" 2>&1
    assertEquals "bmu with no args must exit 1" 1 $?
    grep -q "usage: bmu" "${SHUNIT_TMPDIR}/bmu-noargs.log"
    assertTrue "bmu with no args did not show usage" $?
}

testBmuUnrecognizedFirstArgFallsThroughToBackup() {
    # anything not matching a known subcommand - including a directory
    # that happens to share a name with something else entirely - is
    # treated as the backup shorthand's target, not an error
    l_home="${SHUNIT_TMPDIR}/bmufallthroughhome"
    l_checkout="${SHUNIT_TMPDIR}/bmufallthroughcheckout"
    mkdir -p "${l_home}/usr" "${l_checkout}"
    cp -R "${BMU_BIN_SRC}/." "${l_checkout}"
    touch "${l_home}/.zshrc"

    SHELL=/bin/zsh
    export SHELL
    printf '\ny\n\ny\n\ny\n\ny\nn\n' | \
        HOME="${l_home}" "${l_checkout}/backmeup.install.sh" > /dev/null 2>&1
    unset SHELL

    l_src="${l_home}/notasubcommand"
    mkdir -p "${l_src}"
    echo x > "${l_src}/x.txt"

    l_bindir="${l_home}/usr/bmu/bin"
    "${l_bindir}/bmu" "${l_src}" > "${SHUNIT_TMPDIR}/bmu-fallthrough.log" 2>&1
    assertEquals "unrecognized first arg should fall through to backup" 0 $?
    assertTrue "project was not backed up via the fallthrough" \
        "[ -f '${l_home}/Backups/rsyncBackup/notasubcommand/x.txt' ]"
}

testCompletionFilesAreSyntacticallyValid() {
    # Parse-syntax only, not real compinit/TAB-completion behavior - a
    # real interactive zsh+compinit session is disproportionate test
    # machinery for a small static file, same "known, accepted gap"
    # treatment as the untested tar-count-mismatch archive path.
    bash -n "${BMU_BIN_SRC}/shell-integration/bmu-completion.bash"
    assertTrue "bash completion file has a syntax error" $?

    if [ -z "`command -v zsh`" ]; then
        startSkipping
    fi
    zsh -n "${BMU_BIN_SRC}/shell-integration/_bmu"
    assertTrue "zsh completion file has a syntax error" $?
}

#
# rsync detection and core backup behaviour
# -----------------------------------------

testRealRsyncDetected() {
    assertNotNull "no usable rsync detected (BMU_CMDRSYNC empty)" \
        "${BMU_CMDRSYNC}"
    ${BMU_CMDRSYNC} --version 2>/dev/null | head -1 | grep -qi openrsync
    assertFalse "detected rsync identifies as openrsync" $?
}

testBackupRunsExitZero() {
    assertEquals "run 1 (initial backup) failed, see run1.log" 0 ${RUN1_EXIT}
    assertEquals "run 2 (change+delete) failed, see run2.log" 0 ${RUN2_EXIT}
}

testMirrorHasCurrentVersion() {
    # bmug2 layout: the mirror lives directly in sync/<project>, without
    # the old <project>/<project> double nesting
    assertEquals "hello v2 with different length" \
        "`cat \"${SB}/sync/myproject/file1.txt\" 2>/dev/null`"
}

testMirrorIsNotDoubleNested() {
    [ -d "${SB}/sync/myproject/myproject" ]
    assertFalse "old double-nested layout was created" $?
}

testMirrorDropsDeletedFile() {
    # openrsync regression: with --backup active it ignores --delete and
    # the deleted file stays in the mirror forever
    [ -e "${SB}/sync/myproject/sub/file2.txt" ]
    assertFalse "deleted file still present in the mirror" $?
}

testChangedFileOldVersionArchived() {
    assertNotNull "no B-<date> backup dir was created" "${BKDIR}"
    assertEquals "hello v1" \
        "`cat \"${BKDIR}/file1.txt\" 2>/dev/null`"
}

testDeletedFileArchived() {
    # rsync >= 3.4 regression: delete-phase make_backup failed with
    # "File exists" when the backup dir path had 2+ missing components
    assertEquals "doomed file" \
        "`cat \"${BKDIR}/sub/file2.txt\" 2>/dev/null`"
}

testFilelistCreated() {
    l_filelist="${BKDIR}.filelist"
    assertTrue "missing filelist ${l_filelist}" "[ -f '${l_filelist}' ]"
    grep -q "file1.txt" "${l_filelist}" 2>/dev/null
    assertTrue "filelist does not mention file1.txt" $?
}

testRefusesWithoutUsableRsync() {
    # simulate a machine where detection finds nothing: override the
    # detected command with an empty one at the end of the setup file
    l_dir="${SHUNIT_TMPDIR}/bmu-norsync"
    rm -rf "${l_dir}"
    cp -R "${SB}/bin" "${l_dir}"
    echo 'BMU_CMDRSYNC=""' >> "${l_dir}/backmeup.setup.sh"
    "${l_dir}/backmeup.sh" "${SB}/src/myproject" > "${l_dir}/run.log" 2>&1
    assertEquals "must refuse to run without a usable rsync" 1 $?
    grep -q "ERROR" "${l_dir}/run.log"
    assertTrue "no ERROR message shown to the user" $?
}

testBackupNoOpRunCreatesNoSnapshot() {
    l_src="${SHUNIT_TMPDIR}/bmu/src/noopproj"
    mkdir -p "${l_src}"
    echo "steady" > "${l_src}/steady.txt"
    "${SB}/bin/backmeup.sh" "${l_src}" > /dev/null 2>&1
    sleep 1
    # run again with nothing changed at all
    "${SB}/bin/backmeup.sh" "${l_src}" > "${SB}/noop.log" 2>&1
    assertEquals "a no-op backup run must still exit 0" 0 $?
    l_count=`ls -d "${SB}/sync-BP/noopproj"/B-*/ 2>/dev/null | wc -l`
    assertEquals "a snapshot was created for a run that changed nothing" \
        0 `expr ${l_count}`
    assertTrue ".bmulastrun not written by a successful no-op run" \
        "[ -f '${SB}/sync-BP/noopproj/.bmulastrun' ]"
}

testBackupPropagatesRsyncFailureExitCode() {
    # a script wrapping rsync should surface rsync's own failure, not
    # whichever unrelated "if" happened to run last in the script
    l_dir="${SHUNIT_TMPDIR}/bmu-rsyncfail"
    rm -rf "${l_dir}"
    cp -R "${SB}/bin" "${l_dir}"
    l_fake="${SHUNIT_TMPDIR}/fake-failing-rsync"
    mkdir -p "${l_fake}"
    printf '#!/bin/sh\nexit 2\n' > "${l_fake}/fakersync"
    chmod +x "${l_fake}/fakersync"
    echo "BMU_CMDRSYNC=\"${l_fake}/fakersync\"" >> "${l_dir}/backmeup.setup.sh"

    l_src="${SHUNIT_TMPDIR}/bmu/src/rsyncfailproj"
    mkdir -p "${l_src}"
    echo x > "${l_src}/x.txt"
    "${l_dir}/backmeup.sh" "${l_src}" > "${l_dir}/run.log" 2>&1
    assertEquals "script must exit with rsync's own failure code" 2 $?
    assertFalse ".bmulastrun written despite rsync failing" \
        "[ -f '${SB}/sync-BP/rsyncfailproj/.bmulastrun' ]"
}

testBackupRefusesWhenAnotherRunHoldsTheLock() {
    l_src="${SHUNIT_TMPDIR}/bmu/src/lockedproj"
    mkdir -p "${l_src}"
    echo "content" > "${l_src}/file.txt"

    # Manually acquire the exact lock backmeup.sh would take for this
    # project - a deterministic stand-in for a real overlapping run
    # (GUI interval schedule, Run Now, and a cron entry can all target
    # the same project), without racing real background processes.
    . "${SB}/bin/backmeup.shellfunctions.sh"
    l_lockdir="${SB}/sync-BP/lockedproj/.bmulock"
    mkdir -p "${SB}/sync-BP/lockedproj"
    bmuAcquireLock "${l_lockdir}"
    assertTrue "test setup: failed to acquire the simulated lock" $?

    "${SB}/bin/backmeup.sh" "${l_src}" > "${SB}/locked.log" 2>&1
    assertEquals "a run should refuse to start while the lock is held" 1 $?
    grep -q "already in progress" "${SB}/locked.log"
    assertTrue "expected an 'already in progress' error message" $?
    assertFalse "mirror must not be created while locked" \
        "[ -e '${SB}/sync/lockedproj' ]"

    bmuReleaseLock "${l_lockdir}"
    "${SB}/bin/backmeup.sh" "${l_src}" > "${SB}/unlocked.log" 2>&1
    assertEquals "run should succeed once the lock is released" 0 $?
    assertTrue "mirror should exist after the lock-free run" \
        "[ -f '${SB}/sync/lockedproj/file.txt' ]"
}

testBackupReclaimsStaleLockFromDeadPid() {
    l_src="${SHUNIT_TMPDIR}/bmu/src/staleproj"
    mkdir -p "${l_src}"
    echo "content" > "${l_src}/file.txt"

    # A pid essentially guaranteed to no longer be running: a background
    # subshell that has already exited by the time we read $!.
    (exit 0) &
    l_deadpid=$!
    wait "${l_deadpid}" 2>/dev/null

    l_lockdir="${SB}/sync-BP/staleproj/.bmulock"
    mkdir -p "${l_lockdir}"
    echo "${l_deadpid}" > "${l_lockdir}/pid"

    "${SB}/bin/backmeup.sh" "${l_src}" > "${SB}/stale.log" 2>&1
    assertEquals "a stale lock should be reclaimed, not block the run" 0 $?
    grep -q "removing a stale lock" "${SB}/stale.log"
    assertTrue "expected a stale-lock warning" $?
    assertFalse "lock dir should be gone after a successful run" \
        "[ -d '${l_lockdir}' ]"
}

testOldLayoutGuardIgnoresLegitimateSameNamedSubdir() {
    # a project whose SOURCE legitimately contains a subdirectory with
    # the same name as itself ends up looking exactly like the old
    # double-nested layout by coincidence; the guard must not refuse it
    l_src="${SHUNIT_TMPDIR}/bmu/src/legitproj"
    mkdir -p "${l_src}/legitproj"
    echo "nested legit file" > "${l_src}/legitproj/inner.txt"
    "${SB}/bin/backmeup.sh" "${l_src}" > "${SB}/legit1.log" 2>&1
    assertEquals "first backup of legit same-named-subdir project failed" 0 $?
    assertTrue "expected coincidental nesting in the mirror" \
        "[ -d '${SB}/sync/legitproj/legitproj' ]"

    "${SB}/bin/backmeup.sh" "${l_src}" > "${SB}/legit2.log" 2>&1
    assertEquals "legit same-named-subdir project was wrongly refused" 0 $?
    grep -q "old bmu layout detected" "${SB}/legit2.log"
    assertFalse "false positive: legit project flagged as old layout" $?
}

#
# indexing and search (skipped when no updatedb is available)
# -----------------------------------------------------------

testBackupWritesLiveFilelistForImmediateSearch() {
    # Works even with no updatedb installed - unlike the old per-run
    # indexing this replaces, so no skip guard here.
    l_src="${SHUNIT_TMPDIR}/bmu/src/freshnessproj"
    mkdir -p "${l_src}"
    echo "fresh content" > "${l_src}/freshfile.txt"
    "${SB}/bin/backmeup.sh" "${l_src}" > /dev/null 2>&1

    assertTrue "live filelist should exist for the project" \
        "[ -f '${SB}/sync-BP/freshnessproj.filelist' ]"
    grep -q "freshfile.txt" "${SB}/sync-BP/freshnessproj.filelist"
    assertTrue "live filelist should mention the freshly-backed-up file" $?

    l_hit=`"${SB}/bin/backmeup.locate.sh" freshfile.txt`
    echo "${l_hit}" | grep -q "freshnessproj/freshfile.txt"
    assertTrue "search should find the fresh file without ever running updatedb" $?
    echo "${l_hit}" | grep -q "(live)"
    assertTrue "the hit should be tagged (live)" $?
}

testLocateJsonReportsLiveSource() {
    l_src="${SHUNIT_TMPDIR}/bmu/src/freshnessjsonproj"
    mkdir -p "${l_src}"
    echo "fresh json content" > "${l_src}/freshjson.txt"
    "${SB}/bin/backmeup.sh" "${l_src}" > /dev/null 2>&1

    l_json=`"${SB}/bin/backmeup.locate.sh" --json freshjson.txt`
    echo "${l_json}" | grep -q '"source":"live"'
    assertTrue "json output should tag the hit as live source" $?
    echo "${l_json}" | grep -q '"live":1'
    assertTrue "json counts should report 1 live hit" $?
}

testLocateJsonEscapesBackslashAndQuoteInPaths() {
    # The JSON path's escaping (backslash first, then quote) moved
    # from a per-result subprocess to one native awk pass - this
    # confirms the new code still escapes correctly, not just fast.
    l_src="${SHUNIT_TMPDIR}/bmu/src/escapejsonproj"
    mkdir -p "${l_src}"
    l_weirdname='back\slash"quote.txt'
    echo "weird name content" > "${l_src}/${l_weirdname}"
    "${SB}/bin/backmeup.sh" "${l_src}" > /dev/null 2>&1

    "${SB}/bin/backmeup.locate.sh" --json quote.txt \
        > "${SHUNIT_TMPDIR}/escapejson.log" 2>&1
    assertEquals "backmeup.locate.sh --json failed on a backslash/quote path" \
        0 $?

    BMU_EXPECTED_NAME="${l_weirdname}" python3 -c "
import json, os
d = json.load(open('${SHUNIT_TMPDIR}/escapejson.log'))
expected = os.environ['BMU_EXPECTED_NAME']
paths = [r['path'] for r in d['results']]
assert len(paths) == 1, paths
assert os.path.basename(paths[0]) == expected, (paths[0], expected)
"
    assertTrue \
        "JSON was invalid, or the escaped path did not decode back to the real filename" \
        $?
}

testLocateJsonHandlesLargeResultSetsQuickly() {
    # Real bug, found and fixed: the JSON path used to fork two
    # subprocesses per matched result (bmuJsonEscape) plus grow a
    # shell string one result at a time - fine for a handful of hits,
    # confirmed for real to hang for minutes at realistic scale (a
    # 20k-line filelist, an unselective one-letter pattern). This is a
    # lighter regression guard - a few thousand lines, not tens of
    # thousands - with a generous but meaningful time bound the old
    # code would have blown through by orders of magnitude on any
    # machine. A distinctive marker pattern, not a real word, so the
    # count can't collide with anything else the shared sandbox
    # happens to contain by the time this test runs.
    l_fl="${SB}/sync-BP/perfjsonproj.filelist"
    i=0
    while [ $i -lt 3000 ]; do
        echo "perfjsonproj/zzzperfmarkerxyz${i}.txt" >> "${l_fl}"
        i=`expr $i + 1`
    done

    l_bmu_timeout=""
    if command -v timeout > /dev/null 2>&1; then
        l_bmu_timeout="timeout 15"
    elif command -v gtimeout > /dev/null 2>&1; then
        l_bmu_timeout="gtimeout 15"
    fi
    ${l_bmu_timeout} "${SB}/bin/backmeup.locate.sh" --json zzzperfmarkerxyz \
        > "${SHUNIT_TMPDIR}/perfjson.log" 2>&1
    assertEquals "large-result-set json search timed out or failed" 0 $?

    python3 -c "
import json
d = json.load(open('${SHUNIT_TMPDIR}/perfjson.log'))
assert d['counts']['live'] == 3000, d['counts']
assert len(d['results']) == 3000, len(d['results'])
"
    assertTrue "large-result-set json output was invalid or had the wrong count" $?

    rm -f "${l_fl}"
}

testLocateJsonNeverTruncatesResults() {
    # The CLI's own contract, restored after a real bug: an earlier
    # version capped results server-side to protect the GUI from
    # rendering too many DOM rows, breaking "the CLI stays compatible
    # with any GUI version" - a GUI newer than the installed CLI
    # crashed outright on a field the old CLI didn't send. Pagination
    # belongs in the GUI, operating on the complete result set; the
    # CLI must never silently drop a match. A modest, deliberate
    # fixture (not the 3000-line perf one above, which is about speed
    # - this one is specifically about completeness).
    l_fl="${SB}/sync-BP/nocapjsonproj.filelist"
    i=0
    while [ $i -lt 50 ]; do
        echo "nocapjsonproj/zzznocapmarkerxyz${i}.txt" >> "${l_fl}"
        i=`expr $i + 1`
    done

    "${SB}/bin/backmeup.locate.sh" --json zzznocapmarkerxyz \
        > "${SHUNIT_TMPDIR}/nocapjson.log" 2>&1
    python3 -c "
import json
d = json.load(open('${SHUNIT_TMPDIR}/nocapjson.log'))
assert d['counts']['live'] == 50, d['counts']
assert len(d['results']) == 50, len(d['results'])
"
    assertTrue "the CLI must return every match, never a silently truncated subset" $?

    rm -f "${l_fl}"
}

testLiveFilelistRefreshesOnEachRun() {
    l_src="${SHUNIT_TMPDIR}/bmu/src/refreshproj"
    mkdir -p "${l_src}"
    echo x > "${l_src}/stays.txt"
    echo y > "${l_src}/goes.txt"
    "${SB}/bin/backmeup.sh" "${l_src}" > /dev/null 2>&1
    grep -q "goes.txt" "${SB}/sync-BP/refreshproj.filelist"
    assertTrue "first run's live filelist should mention goes.txt" $?

    sleep 1
    rm "${l_src}/goes.txt"
    "${SB}/bin/backmeup.sh" "${l_src}" > /dev/null 2>&1
    grep -q "goes.txt" "${SB}/sync-BP/refreshproj.filelist"
    assertFalse "live filelist must be replaced, not appended - goes.txt was deleted" $?
    grep -q "stays.txt" "${SB}/sync-BP/refreshproj.filelist"
    assertTrue "live filelist should still mention stays.txt" $?
}

testSearchFindsCurrentAndHistory() {
    [ -z "${BMU_CMDUPDATEDB}" ] && startSkipping
    "${SB}/bin/backmeup.updatedb.sh" > "${SB}/updatedb.log" 2>&1
    assertEquals "backmeup.updatedb.sh failed, see updatedb.log" 0 $?
    l_out=`"${SB}/bin/backmeup.locate.sh" file1 2>/dev/null`
    echo "${l_out}" | grep -q "sync/myproject/file1.txt"
    assertTrue "search misses the current version of file1" $?
    echo "${l_out}" | grep -q "sync-BP/myproject/B-.*/file1.txt"
    assertTrue "search misses the archived version of file1" $?
}

testSearchFindsDeletedFile() {
    [ -z "${BMU_CMDUPDATEDB}" ] && startSkipping
    "${SB}/bin/backmeup.locate.sh" file2 2>/dev/null \
        | grep -q "sync-BP/myproject/B-.*/sub/file2.txt"
    assertTrue "search misses the deleted (archived) file2" $?
}

testLocateWorksWithoutLocateInstalled() {
    # simulate a machine with no locate: the archived-filelist grep
    # fallback must still work, with zero dependency on findutils
    l_dir="${SHUNIT_TMPDIR}/bmu-nolocate"
    rm -rf "${l_dir}"
    cp -R "${SB}/bin" "${l_dir}"
    echo 'BMU_CMDLOCATE=""' >> "${l_dir}/backmeup.setup.sh"

    l_src="${SHUNIT_TMPDIR}/bmu/src/nolocateproj"
    mkdir -p "${l_src}"
    echo "findable" > "${l_src}/needle.txt"
    "${l_dir}/backmeup.sh" "${l_src}" > /dev/null 2>&1
    sleep 1
    rm "${l_src}/needle.txt"
    "${l_dir}/backmeup.sh" "${l_src}" > /dev/null 2>&1
    l_bk=`ls -d "${SB}/sync-BP/nolocateproj"/B-*/ 2>/dev/null | head -1`
    l_bk="${l_bk%/}"
    sleep 1
    "${l_dir}/backmeup.archive.sh" nolocateproj 0 > /dev/null 2>&1

    "${l_dir}/backmeup.locate.sh" needle 2>/dev/null \
        | grep -q "`basename \"${l_bk}\"`/needle.txt (archived)"
    assertTrue "grep fallback did not find the archived file without locate" $?
}

testSearchOnlyMatchesOwnBasenameNotAncestorDirName() {
    # Real bug, found by hand: searching for a term that's a substring
    # of a project/directory name (e.g. "zork" matching "zorkproj")
    # used to return every single file under it too, even files whose
    # own name has nothing to do with the term - because the search
    # matched the whole path, not just each entry's own name. A search
    # should only report a nested file when the term is actually
    # present in that file's own name, not merely because some
    # ancestor directory happens to contain it.
    l_src="${SHUNIT_TMPDIR}/bmu/src/zorkproj"
    mkdir -p "${l_src}/sub"
    echo "unrelated" > "${l_src}/sub/unrelated.txt"
    echo "has the term" > "${l_src}/zork-notes.txt"
    "${SB}/bin/backmeup.sh" "${l_src}" > /dev/null 2>&1

    l_out=`"${SB}/bin/backmeup.locate.sh" zork 2>/dev/null`
    echo "${l_out}" | grep -q "zorkproj/zork-notes.txt"
    assertTrue "search misses the file whose own name has the term" $?
    echo "${l_out}" | grep -q "unrelated.txt"
    assertFalse "search must not report a nested file by its ancestor dir's name alone" $?
}

#
# old-layout compatibility: detection, migration, no re-transfer
# --------------------------------------------------------------

testOldLayoutRefusedAndMigrated() {
    # build a fake old-layout mirror for a second project
    l_src="${SHUNIT_TMPDIR}/bmu/src/oldproj"
    mkdir -p "${l_src}/sub"
    echo "old data" > "${l_src}/keep.txt"
    echo "old deep" > "${l_src}/sub/deep.txt"
    mkdir -p "${SB}/sync/oldproj"
    cp -Rp "${l_src}" "${SB}/sync/oldproj/oldproj"

    # 1. backmeup.sh must refuse, not churn the old mirror
    "${SB}/bin/backmeup.sh" "${l_src}" > "${SB}/oldrun.log" 2>&1
    assertEquals "must refuse to run on an old-layout mirror" 1 $?
    grep -q "old bmu layout detected" "${SB}/oldrun.log"
    assertTrue "no old-layout explanation shown" $?
    assertTrue "old mirror was modified by the refused run" \
        "[ -f '${SB}/sync/oldproj/oldproj/keep.txt' ]"

    # 2. migration is an instant rename to the new layout
    "${SB}/bin/backmeup.migrate.sh" oldproj > "${SB}/migrate.log" 2>&1
    assertEquals "migration failed, see migrate.log" 0 $?
    assertTrue "[ -f '${SB}/sync/oldproj/keep.txt' ]"
    [ -d "${SB}/sync/oldproj/oldproj" ]
    assertFalse "nested dir still present after migration" $?

    # 3. the next backup runs clean and re-transfers nothing
    "${SB}/bin/backmeup.sh" "${l_src}" > "${SB}/oldrun2.log" 2>&1
    assertEquals "backup after migration failed" 0 $?
    grep -q "keep.txt\|deep.txt" "${SB}/oldrun2.log"
    assertFalse "files were re-transferred after migration" $?
}

testMigrateRefusesAmbiguousLayout() {
    # a project dir with more than the nested mirror inside could be a
    # new-layout project containing a same-named subdirectory: hands off
    l_dir="${SB}/sync/ambiproj"
    mkdir -p "${l_dir}/ambiproj"
    echo x > "${l_dir}/extra.txt"
    "${SB}/bin/backmeup.migrate.sh" ambiproj > "${SB}/ambi.log" 2>&1
    assertEquals "must refuse ambiguous layout" 1 $?
    assertTrue "ambiguous mirror was modified" \
        "[ -f '${l_dir}/extra.txt' -a -d '${l_dir}/ambiproj' ]"
}

testMigrateNothingToMigrate() {
    # a normal, already-flat project: nothing to do, refuse and don't touch it
    l_dir="${SB}/sync/flatproj"
    mkdir -p "${l_dir}"
    echo x > "${l_dir}/x.txt"
    "${SB}/bin/backmeup.migrate.sh" flatproj > "${SB}/flatmigrate.log" 2>&1
    assertEquals "must refuse when there is no old layout to migrate" 1 $?
    grep -q "no old-layout nesting found" "${SB}/flatmigrate.log"
    assertTrue "no explanation shown for nothing-to-migrate" $?
    assertTrue "flat project was modified" "[ -f '${l_dir}/x.txt' ]"
}

testDryRunChangesNothing() {
    l_src="${SHUNIT_TMPDIR}/bmu/src/dryproj"
    mkdir -p "${l_src}"
    echo "dry data" > "${l_src}/d1.txt"

    # phase 1: dry-run on a project never backed up -> nothing created
    "${SB}/bin/backmeup.sh" --dry-run "${l_src}" > "${SB}/dry1.log" 2>&1
    assertEquals "dry-run failed, see dry1.log" 0 $?
    grep -q "d1.txt" "${SB}/dry1.log"
    assertTrue "dry-run does not preview the transfer" $?
    grep -q "DRY RUN" "${SB}/dry1.log"
    assertTrue "dry-run does not announce itself" $?
    [ -e "${SB}/sync/dryproj" ]
    assertFalse "dry-run created the mirror" $?
    [ -e "${SB}/sync-BP/dryproj" ]
    assertFalse "dry-run created the backup project dir" $?
    l_count=`ls "${SB}/sync/.locate.dir/".locate.db.dryproj.* 2>/dev/null | wc -l`
    assertEquals "dry-run created an index" 0 `expr ${l_count}`

    # phase 2: real backup, delete a file, dry-run (-n alias) must preview
    # the deletion but leave the mirror untouched
    "${SB}/bin/backmeup.sh" "${l_src}" > /dev/null 2>&1
    rm "${l_src}/d1.txt"
    "${SB}/bin/backmeup.sh" -n "${l_src}" > "${SB}/dry2.log" 2>&1
    assertEquals "-n dry-run failed, see dry2.log" 0 $?
    grep -q "deleting d1.txt" "${SB}/dry2.log"
    assertTrue "dry-run does not preview the deletion" $?
    assertTrue "dry-run removed the file from the mirror" \
        "[ -f '${SB}/sync/dryproj/d1.txt' ]"
    # restore so the deletion cannot leak into later tests
    echo "dry data" > "${l_src}/d1.txt"
}

testWorksWithSpacesInPaths() {
    # everything spaced: install dir, sync dirs, project name, file names
    l_sb="${SHUNIT_TMPDIR}/bmu sp"
    mkdir -p "${l_sb}/src/my project/sub dir" \
             "${l_sb}/sync/.locate.dir" "${l_sb}/sync-BP"
    cp -R "${BMU_BIN_SRC}" "${l_sb}/bin"
    sed -e "s|\${HOME}/Backups/rsyncBackup|${l_sb}/sync|" \
        "${l_sb}/bin/backmeup.setup.sh.template" > "${l_sb}/bin/backmeup.setup.sh"

    echo "sp v1" > "${l_sb}/src/my project/a file.txt"
    echo "sp doomed" > "${l_sb}/src/my project/sub dir/gone file.txt"
    "${l_sb}/bin/backmeup.sh" "${l_sb}/src/my project" > "${l_sb}/run1.log" 2>&1
    assertEquals "run 1 with spaces failed, see run1.log" 0 $?
    sleep 1
    echo "sp v2 changed" > "${l_sb}/src/my project/a file.txt"
    rm "${l_sb}/src/my project/sub dir/gone file.txt"
    "${l_sb}/bin/backmeup.sh" "${l_sb}/src/my project" > "${l_sb}/run2.log" 2>&1
    assertEquals "run 2 with spaces failed, see run2.log" 0 $?

    assertEquals "sp v2 changed" \
        "`cat \"${l_sb}/sync/my project/a file.txt\" 2>/dev/null`"
    [ -e "${l_sb}/sync/my project/sub dir/gone file.txt" ]
    assertFalse "deleted file still in mirror (spaced paths)" $?
    l_bk=`ls -d "${l_sb}/sync-BP/my project"/B-*/ 2>/dev/null | head -1`
    assertEquals "sp v1" "`cat \"${l_bk}a file.txt\" 2>/dev/null`"
    assertEquals "sp doomed" "`cat \"${l_bk}sub dir/gone file.txt\" 2>/dev/null`"
}

testStatusReport() {
    # the real backup runs in oneTimeSetUp recorded a last-run stamp
    assertTrue "no .bmulastrun stamp recorded by backmeup.sh" \
        "[ -f '${SB}/sync-BP/myproject/.bmulastrun' ]"

    l_out=`"${SB}/bin/backmeup.status.sh" 2>&1`
    assertEquals "status script failed" 0 $?
    echo "${l_out}" | grep -q "^myproject "
    assertTrue "status misses the myproject row" $?
    # last-change column shows the snapshot timestamp, humanized
    l_stamp=`basename "${BKDIR}" | sed 's/^B-\(....\)\(..\)\(..\)-\(..\)\(..\)\(..\)$/\1-\2-\3 \4:\5:\6/'`
    echo "${l_out}" | grep -q "${l_stamp}"
    assertTrue "status misses last-change timestamp '${l_stamp}'" $?

    # old-layout mirrors are flagged with the migration command
    mkdir -p "${SB}/sync/legacyproj/legacyproj"
    l_out=`"${SB}/bin/backmeup.status.sh" 2>&1`
    echo "${l_out}" | grep -q "OLD LAYOUT: run backmeup.migrate.sh legacyproj"
    assertTrue "old-layout project not flagged" $?
    rm -rf "${SB}/sync/legacyproj"
}

testStatusNoProjectsFound() {
    l_dir="${SHUNIT_TMPDIR}/bmu-emptystatus"
    rm -rf "${l_dir}"
    mkdir -p "${l_dir}/sync/.locate.dir" "${l_dir}/sync-BP"
    cp -R "${SB}/bin" "${l_dir}/bin"
    sed -e "s|${SB}/sync|${l_dir}/sync|" "${SB}/bin/backmeup.setup.sh" \
        > "${l_dir}/bin/backmeup.setup.sh"
    l_out=`"${l_dir}/bin/backmeup.status.sh" 2>&1`
    assertEquals "status failed on an empty SYNC dir" 0 $?
    echo "${l_out}" | grep -q "no projects found"
    assertTrue "status did not report an empty SYNC dir" $?
}

testStatusHandlesMirrorOnlyProject() {
    # a project dropped straight into SYNC by hand, never backed up via
    # backmeup.sh: no history dir at all exists for it yet
    mkdir -p "${SB}/sync/manualproj"
    echo x > "${SB}/sync/manualproj/x.txt"
    l_out=`"${SB}/bin/backmeup.status.sh" 2>&1`
    echo "${l_out}" | grep -q "^manualproj *- *- *0"
    assertTrue "mirror-only project not reported with '-' placeholders" $?
    rm -rf "${SB}/sync/manualproj"
}

testStatusJsonMatchesTextReport() {
    # Ground truth read straight off disk, not the human table's padded
    # columns - LAST RUN/LAST CHANGE each embed a space ("YYYY-MM-DD
    # HH:MM:SS"), so naive whitespace field-splitting of that table
    # lands on the wrong column; --json exists precisely so nothing,
    # including this test, has to parse it.
    l_json=`"${SB}/bin/backmeup.status.sh" --json 2>&1`
    assertEquals "status --json failed" 0 $?
    echo "${l_json}" | python3 -c "import json,sys; json.load(sys.stdin)"
    assertTrue "status --json is not valid JSON" $?
    echo "${l_json}" | grep -q '"name":"myproject"'
    assertTrue "status --json misses the myproject entry" $?

    l_realsnaps=`ls -d "${SB}/sync-BP/myproject"/B-*/ 2>/dev/null | wc -l | tr -d ' '`
    l_snaps=`echo "${l_json}" | python3 -c \
        "import json,sys; d=json.load(sys.stdin); print([p for p in d['projects'] if p['name']=='myproject'][0]['snapshot_count'])"`
    assertEquals "snapshot_count disagrees with the real B-<date> dir count" \
        "${l_realsnaps}" "${l_snaps}"

    l_msizekb=`echo "${l_json}" | python3 -c \
        "import json,sys; d=json.load(sys.stdin); print([p for p in d['projects'] if p['name']=='myproject'][0]['mirror_size_kb'])"`
    assertTrue "mirror_size_kb is not a positive integer" \
        "[ '${l_msizekb}' -gt 0 ]"
}

testDiskReportProducesAggregateTotals() {
    # Phase 1 of the disk-size project: backmeup.disk.sh rolls up
    # SYNC/HISTORY across every project in one report, plus an
    # honest estimate of what off-site replication would push.
    l_out=`"${SB}/bin/backmeup.disk.sh" 2>&1`
    assertEquals "disk report failed" 0 $?
    echo "${l_out}" | grep -q "BMU disk usage"
    assertTrue "disk report missing its heading" $?
    echo "${l_out}" | grep -q "SYNC total:"
    assertTrue "disk report missing SYNC total row" $?
    echo "${l_out}" | grep -q "HISTORY total:"
    assertTrue "disk report missing HISTORY total row" $?
    echo "${l_out}" | grep -q "Replicate estimate:"
    assertTrue "disk report missing replicate estimate row" $?
    echo "${l_out}" | grep -q "estimate"
    assertTrue "report must call out that the remote number is an estimate, not a measurement" $?
}

testDiskReportJsonIsStructurallyValid() {
    l_json=`"${SB}/bin/backmeup.disk.sh" --json 2>&1`
    assertEquals "disk --json failed" 0 $?
    echo "${l_json}" | python3 -c "import json,sys; json.load(sys.stdin)"
    assertTrue "disk --json is not valid JSON" $?
    for l_key in sync_total_kb history_total_kb replicate_estimate_kb projects sync_dir history_dir; do
        echo "${l_json}" | python3 -c \
            "import json,sys; d=json.load(sys.stdin); assert '${l_key}' in d, 'missing ${l_key}'"
        assertTrue "disk --json missing top-level key: ${l_key}" $?
    done
    # Per-project row exists for the real project the suite set up
    echo "${l_json}" | python3 -c \
        "import json,sys; d=json.load(sys.stdin); assert any(p['name']=='myproject' for p in d['projects']), d"
    assertTrue "disk --json missing the myproject row" $?
    # Sums are nonnegative integers
    for l_key in sync_total_kb history_total_kb replicate_estimate_kb; do
        l_v=`echo "${l_json}" | python3 -c \
            "import json,sys; print(json.load(sys.stdin)['${l_key}'])"`
        assertTrue "disk --json ${l_key} should be numeric, got: ${l_v}" \
            "[ '${l_v}' -ge 0 ]"
    done
}

testDiskReportHonorsReplicateClassNoneSidecar() {
    # Mirrors how backmeup.replicate.sh reads the same sidecar: a
    # project marked replicate_class=none should still contribute to
    # SYNC/HISTORY totals (it's still backed up locally), but drop
    # out of the replicate_estimate_kb total (it's never pushed).
    l_src="${SHUNIT_TMPDIR}/bmu/src/noreplproj"
    mkdir -p "${l_src}"
    dd if=/dev/zero of="${l_src}/filler" bs=1024 count=128 > /dev/null 2>&1
    "${SB}/bin/backmeup.sh" "${l_src}" > /dev/null 2>&1
    assertEquals "setup backup failed" 0 $?
    # The class sidecar goes in HISTORY/<project>/.bmureplicate-class
    echo "none" > "${SB}/sync-BP/noreplproj/.bmureplicate-class"

    l_json=`"${SB}/bin/backmeup.disk.sh" --json 2>&1`
    assertEquals "disk --json failed" 0 $?
    # Project row reports the class
    l_class=`echo "${l_json}" | python3 -c \
        "import json,sys; d=json.load(sys.stdin); print([p for p in d['projects'] if p['name']=='noreplproj'][0]['replicate_class'])"`
    assertEquals "replicate_class not read back as 'none'" "none" "${l_class}"

    # Estimate must NOT include this project's sync_kb + history_kb
    python3 -c "
import json,sys
d=json.loads('''${l_json}''')
excluded = sum(p['sync_kb']+p['history_kb'] for p in d['projects'] if p['replicate_class']=='none')
included = sum(p['sync_kb']+p['history_kb'] for p in d['projects'] if p['replicate_class']!='none')
assert excluded > 0, 'test setup: no excluded bytes - check the dd filler'
assert d['replicate_estimate_kb'] == included, \
    f\"estimate {d['replicate_estimate_kb']} should equal included {included}, not total {included+excluded}\"
"
    assertTrue "replicate_estimate_kb includes a class=none project" $?
    # Cleanup so later tests aren't polluted by the sidecar
    rm -f "${SB}/sync-BP/noreplproj/.bmureplicate-class"
    rm -rf "${l_src}" "${SB}/sync/noreplproj" "${SB}/sync-BP/noreplproj"
}

testDiskReportBudgetJsonNullWhenNotSet() {
    # Phase 2 of the disk-size project: backmeup.disk.sh gains a
    # `budget` section and per-project budget fields. With neither
    # BMU_SYNC_WARN_BYTES / BMU_HISTORY_WARN_BYTES set AND no
    # .bmubudget sidecars present, every budget field must come back
    # as JSON null (not 0, not ""); sync_over / history_over must be
    # false. Regression guard: Phase 1's output parsers had no budget
    # keys at all, so the shape has to grow compatibly.
    l_json=`"${SB}/bin/backmeup.disk.sh" --json 2>&1`
    assertEquals "disk --json failed" 0 $?
    echo "${l_json}" | python3 -c "
import json, sys
d = json.load(sys.stdin)
b = d.get('budget')
assert b is not None, 'missing budget section'
assert b['sync_warn_bytes'] is None, f'expected null, got {b[\"sync_warn_bytes\"]}'
assert b['history_warn_bytes'] is None, f'expected null, got {b[\"history_warn_bytes\"]}'
assert b['sync_over'] is False, b
assert b['history_over'] is False, b
# Per-project budget fields also null when nothing is configured
for p in d['projects']:
    assert p['sync_warn_bytes'] is None, p
    assert p['history_warn_bytes'] is None, p
    assert p['sync_over'] is False, p
    assert p['history_over'] is False, p
"
    assertTrue "budget section missing or wrong shape when nothing is configured" $?
}

testBackmeupSilentWhenNoBudgetSet() {
    # Shell is warn-only. With no budget set, a normal backmeup.sh run
    # must not print any "WARNING: SYNC..." / "WARNING: HISTORY..." line
    # - the warning text is noise when the user hasn't opted in.
    l_src="${SHUNIT_TMPDIR}/bmu/src/bgt_silent"
    mkdir -p "${l_src}"
    echo "content" > "${l_src}/data.txt"
    l_log="${SB}/bgt-silent.log"
    "${SB}/bin/backmeup.sh" "${l_src}" > "${l_log}" 2>&1
    assertEquals "backmeup.sh failed on silent case" 0 $?
    grep -q "WARNING: SYNC" "${l_log}"
    assertFalse "unexpected SYNC warning when no budget set" $?
    grep -q "WARNING: HISTORY" "${l_log}"
    assertFalse "unexpected HISTORY warning when no budget set" $?
    rm -rf "${l_src}" "${SB}/sync/bgt_silent" "${SB}/sync-BP/bgt_silent"
}

testBackmeupWarnsOnOverBudgetGlobalSync() {
    # Global BMU_SYNC_WARN_BYTES set small; project is above it; expect
    # a one-line WARNING: SYNC for '<project>' naming the overage and
    # the no-automatic-action language. Must NOT exit non-zero -
    # warning is purely informational.
    l_src="${SHUNIT_TMPDIR}/bmu/src/bgt_global"
    mkdir -p "${l_src}"
    dd if=/dev/zero of="${l_src}/filler" bs=1024 count=256 > /dev/null 2>&1

    # Make a temp install with a global SYNC budget of 1 byte
    # (guaranteed to be exceeded). Can't just edit SB's setup.sh in
    # place - that's shared with every other test; build a one-off.
    l_home="${SHUNIT_TMPDIR}/bgt_global_home"
    mkdir -p "${l_home}/usr" "${l_home}/checkout"
    cp -R "${BMU_BIN_SRC}/." "${l_home}/checkout"
    "${l_home}/checkout/backmeup.install.sh" \
        --sync-dir="${l_home}/sync" --backup-dir="${l_home}/sync-BP" \
        --index-dir="${l_home}/sync/.locate.dir" --install-dir="${l_home}/usr/bmu" \
        < /dev/null > "${SHUNIT_TMPDIR}/bgt_global-install.log" 2>&1
    assertEquals "bgt global install failed" 0 $?

    # Append the budget. Keep BMU_HISTORY_WARN_BYTES unset; we only
    # want the SYNC warning to fire.
    echo 'BMU_SYNC_WARN_BYTES="1"' >> "${l_home}/usr/bmu/bin/backmeup.setup.sh"

    l_log="${SHUNIT_TMPDIR}/bgt_global-run.log"
    "${l_home}/usr/bmu/bin/backmeup.sh" "${l_src}" > "${l_log}" 2>&1
    assertEquals "backmeup.sh must not exit non-zero on budget warning" 0 $?
    grep -q "WARNING: SYNC for 'bgt_global'" "${l_log}"
    assertTrue "missing SYNC WARNING line" $?
    grep -q "No automatic action taken" "${l_log}"
    assertTrue "warning must spell out no-automatic-action discipline" $?
    # Must NOT also fire a HISTORY warning when only SYNC budget is set
    grep -q "WARNING: HISTORY" "${l_log}"
    assertFalse "HISTORY warning fired unexpectedly" $?
}

testBackmeupPerSourceSidecarOverridesGlobal() {
    # Per-source .bmubudget HISTORY_WARN_BYTES overrides the global
    # default. Setup: tiny global budget set (would fire on its own);
    # per-source sidecar sets a huge one. Expect NO HISTORY warning.
    # This is the specific regression guard for the shell-warn
    # precedence contract documented in PROJECT_disk-size.md.
    l_src="${SHUNIT_TMPDIR}/bmu/src/bgt_override"
    mkdir -p "${l_src}"
    echo "trivial" > "${l_src}/x.txt"

    l_home="${SHUNIT_TMPDIR}/bgt_override_home"
    mkdir -p "${l_home}/usr" "${l_home}/checkout"
    cp -R "${BMU_BIN_SRC}/." "${l_home}/checkout"
    "${l_home}/checkout/backmeup.install.sh" \
        --sync-dir="${l_home}/sync" --backup-dir="${l_home}/sync-BP" \
        --index-dir="${l_home}/sync/.locate.dir" --install-dir="${l_home}/usr/bmu" \
        < /dev/null > "${SHUNIT_TMPDIR}/bgt_override-install.log" 2>&1
    assertEquals "bgt override install failed" 0 $?
    # Global budget that would trigger (1 byte).
    echo 'BMU_HISTORY_WARN_BYTES="1"' >> "${l_home}/usr/bmu/bin/backmeup.setup.sh"
    # First backup so HISTORY/<project>/ exists for the sidecar.
    "${l_home}/usr/bmu/bin/backmeup.sh" "${l_src}" > /dev/null 2>&1
    # Now install a per-source override that does NOT trigger.
    echo "HISTORY_WARN_BYTES=999999999999" > "${l_home}/sync-BP/bgt_override/.bmubudget"
    # Run again - the WARNING must now be silent for HISTORY.
    l_log="${SHUNIT_TMPDIR}/bgt_override-run2.log"
    "${l_home}/usr/bmu/bin/backmeup.sh" "${l_src}" > "${l_log}" 2>&1
    grep -q "WARNING: HISTORY for 'bgt_override'" "${l_log}"
    assertFalse "per-source sidecar failed to suppress the global budget warning" $?
}

testBackmeupIgnoresMalformedBudgetSidecar() {
    # Permissive discipline from docs/PROJECT_disk-size.md: a typo in
    # .bmubudget reads as "not set", falls back to the global default.
    # NEVER a crash, non-zero exit, or warning text that references
    # the typo'd value.
    l_src="${SHUNIT_TMPDIR}/bmu/src/bgt_malformed"
    mkdir -p "${l_src}"
    echo "x" > "${l_src}/x.txt"

    l_home="${SHUNIT_TMPDIR}/bgt_malformed_home"
    mkdir -p "${l_home}/usr" "${l_home}/checkout"
    cp -R "${BMU_BIN_SRC}/." "${l_home}/checkout"
    "${l_home}/checkout/backmeup.install.sh" \
        --sync-dir="${l_home}/sync" --backup-dir="${l_home}/sync-BP" \
        --index-dir="${l_home}/sync/.locate.dir" --install-dir="${l_home}/usr/bmu" \
        < /dev/null > "${SHUNIT_TMPDIR}/bgt_malformed-install.log" 2>&1
    assertEquals "bgt malformed install failed" 0 $?
    "${l_home}/usr/bmu/bin/backmeup.sh" "${l_src}" > /dev/null 2>&1
    # Invalid: non-integer value, extra garbage, bogus key.
    cat > "${l_home}/sync-BP/bgt_malformed/.bmubudget" <<'SIDECAR'
HISTORY_WARN_BYTES=twelve-and-a-half
# comment line - should be ignored
SOMETHING_ELSE=12345
SYNC_WARN_BYTES=
SIDECAR
    l_log="${SHUNIT_TMPDIR}/bgt_malformed-run.log"
    "${l_home}/usr/bmu/bin/backmeup.sh" "${l_src}" > "${l_log}" 2>&1
    assertEquals "malformed sidecar must not break backup" 0 $?
    grep -q "WARNING" "${l_log}"
    assertFalse "malformed sidecar should fall back to unset (no warning), got one anyway" $?
}

testDiskReportShowsVolumeInfo() {
    # Phase 2: backmeup.disk.sh JSON gains a `volumes` object with
    # mount / total_kb / avail_kb per root + same_volume boolean.
    # In the test sandbox, SYNC and HISTORY are siblings so they
    # should share a volume - same_volume: true.
    l_json=`"${SB}/bin/backmeup.disk.sh" --json 2>&1`
    assertEquals "disk --json failed" 0 $?
    echo "${l_json}" | python3 -c "
import json, sys
d = json.load(sys.stdin)
v = d.get('volumes')
assert v is not None, 'missing volumes section'
for side in ('sync','history'):
    assert side in v, f'missing {side}'
    for k in ('mount','total_kb','avail_kb'):
        assert k in v[side], f'missing {side}.{k}'
    # mount must be a string when present (df returned successfully
    # in this test env); total/avail must be integers
    if v[side]['mount'] is not None:
        assert isinstance(v[side]['mount'], str), v[side]
        assert isinstance(v[side]['total_kb'], int), v[side]
        assert isinstance(v[side]['avail_kb'], int), v[side]
# same_volume: true since SYNC + HISTORY are both tempdir siblings
assert v['same_volume'] is True, f'same_volume should be true, got {v[\"same_volume\"]}'
"
    assertTrue "volumes section missing or wrong shape" $?
}

testLocateJsonMatchesTextResults() {
    [ -z "${BMU_CMDUPDATEDB}" ] && startSkipping
    "${SB}/bin/backmeup.updatedb.sh" > "${SB}/jsonlocate-updatedb.log" 2>&1
    assertEquals "backmeup.updatedb.sh failed, see jsonlocate-updatedb.log" 0 $?

    l_json=`"${SB}/bin/backmeup.locate.sh" --json file1.txt 2>&1`
    assertEquals "locate --json failed" 0 $?
    echo "${l_json}" | python3 -c "import json,sys; json.load(sys.stdin)"
    assertTrue "locate --json is not valid JSON" $?
    l_idxcount=`echo "${l_json}" | python3 -c \
        "import json,sys; print(json.load(sys.stdin)['counts']['index'])"`
    assertTrue "locate --json found no indexed hits for file1.txt" \
        "[ '${l_idxcount}' -gt 0 ]"
    l_textcount=`"${SB}/bin/backmeup.locate.sh" file1.txt 2>/dev/null \
        | grep -v '(archived)' | grep -vc '(live)'`
    assertEquals "index count disagrees between --json and text output" \
        "${l_textcount}" "${l_idxcount}"
}

testLocateJsonReportsNotIndexedWithoutUpdatedb() {
    l_dir="${SHUNIT_TMPDIR}/bmu-nolocatejson"
    rm -rf "${l_dir}"
    cp -R "${SB}/bin" "${l_dir}"
    echo 'BMU_CMDLOCATE=""' >> "${l_dir}/backmeup.setup.sh"
    l_json=`"${l_dir}/backmeup.locate.sh" --json file1.txt 2>&1`
    assertEquals "locate --json failed without a locate binary" 0 $?
    l_indexed=`echo "${l_json}" | python3 -c "import json,sys; print(json.load(sys.stdin)['indexed'])"`
    assertEquals "indexed should be false without a locate binary" "False" "${l_indexed}"
}

testUpdatedbFailsCleanlyWithoutUpdatedb() {
    l_dir="${SHUNIT_TMPDIR}/bmu-noupdatedb"
    rm -rf "${l_dir}"
    cp -R "${SB}/bin" "${l_dir}"
    echo 'BMU_CMDUPDATEDB=""' >> "${l_dir}/backmeup.setup.sh"
    "${l_dir}/backmeup.updatedb.sh" > "${l_dir}/run.log" 2>&1
    assertEquals "must fail without an updatedb" 1 $?
    grep -q "ERROR" "${l_dir}/run.log"
    assertTrue "no ERROR message shown to the user" $?
}

#
# off-site replication: copy SYNC/HISTORY to a remote (rclone) on top of
# the local versioning already covered above
# --------------------------------------------------------------------

testReplicateFailsCleanlyWhenNotConfigured() {
    l_dir="${SHUNIT_TMPDIR}/bmu-noreplicate"
    rm -rf "${l_dir}"
    cp -R "${SB}/bin" "${l_dir}"
    "${l_dir}/backmeup.replicate.sh" > "${l_dir}/run.log" 2>&1
    assertEquals "must fail without replication configured" 1 $?
    grep -q "ERROR" "${l_dir}/run.log"
    assertTrue "no ERROR message shown to the user" $?
}

# An unmounted mountpoint is an empty directory. If backmeup.replicate.sh
# runs against an empty source dir, rsync --delete / rclone sync would
# propagate the emptiness and wipe the off-site replica. The .bmumeta
# sentinel (created at install time, never removed) is bmug2's "the
# backup disk is actually here" marker. These two tests verify the
# guard aborts the replicate rather than wiping.
testReplicateRefusesWhenSyncLacksBmumeta() {
    l_dir="${SHUNIT_TMPDIR}/bmu-replicate-nosyncmeta"
    l_src_sync="${SHUNIT_TMPDIR}/bmu-replicate-nosyncmeta-sync"
    l_src_bp="${SHUNIT_TMPDIR}/bmu-replicate-nosyncmeta-sync-BP"
    l_remotesync="${SHUNIT_TMPDIR}/bmu-replicate-nosyncmeta-remote-sync"
    l_remotebp="${SHUNIT_TMPDIR}/bmu-replicate-nosyncmeta-remote-bp"
    rm -rf "${l_dir}" "${l_src_sync}" "${l_src_bp}" "${l_remotesync}" "${l_remotebp}"
    cp -R "${SB}/bin" "${l_dir}"
    # SYNC source = empty mountpoint shape (no .bmumeta). BackUp has it.
    mkdir -p "${l_src_sync}" "${l_src_bp}"
    touch "${l_src_bp}/.bmumeta"
    # Replica side already has content we want preserved.
    mkdir -p "${l_remotesync}" "${l_remotebp}"
    echo "existing" > "${l_remotesync}/precious.txt"
    # Patch sandbox to point at the empty mountpoint shape + a local
    # rsync-backed replicate backend.
    sed -i.bak \
        -e "s|^BMU_DIRRSYNC=.*|BMU_DIRRSYNC=\"${l_src_sync}\"|" \
        -e "s|^BMU_DIRBACKUPS=.*|BMU_DIRBACKUPS=\"${l_src_bp}\"|" \
        "${l_dir}/backmeup.setup.sh"
    {
        echo "BMU_REPLICATE_BACKEND=\"local\""
        echo "BMU_CMDREPLICATE=\"${BMU_CMDRSYNC:-rsync} -a --delete\""
        echo "BMU_REPLICATE_REMOTE_SYNC=\"${l_remotesync}\""
        echo "BMU_REPLICATE_REMOTE_BACKUPS=\"${l_remotebp}\""
    } >> "${l_dir}/backmeup.setup.sh"

    "${l_dir}/backmeup.replicate.sh" > "${l_dir}/run.log" 2>&1
    assertEquals "must refuse to replicate from a SYNC lacking .bmumeta" 1 $?
    grep -q "ERROR.*SYNC.*bmumeta\|ERROR.*SYNC.*not mounted\|ERROR.*SYNC.*mountpoint" "${l_dir}/run.log"
    assertTrue "error message should name the missing SYNC marker" $?
    assertTrue "replica SYNC must be untouched" "[ -f '${l_remotesync}/precious.txt' ]"
}

# Local backend only: if the configured replicate TARGET (the mounted
# cloud folder, external disk, etc.) is on a different filesystem now
# than when it was configured, that usually means the external disk
# isn't mounted and rsync would silently fill the (empty) mountpoint
# on the system disk - a less-visible version of OPEN_ISSUES #1,
# since the system disk doesn't get wiped but DOES grow by SYNC+BackUp
# bytes every run. The test simulates the mismatch by hand-editing
# the captured mountpoint in setup.sh and verifies replicate refuses.
testReplicateLocalRefusesWhenTargetMountChanged() {
    l_home="${SHUNIT_TMPDIR}/localtargetmount"
    l_checkout="${SHUNIT_TMPDIR}/localtargetmount-ck"
    l_fakersync="${SHUNIT_TMPDIR}/localtargetmount-fakersync"
    rm -rf "${l_home}" "${l_checkout}" "${l_fakersync}"
    mkdir -p "${l_checkout}" "${l_fakersync}"
    cp -R "${BMU_BIN_SRC}/." "${l_checkout}"
    # fake rsync so we can detect if it was called at all (if the
    # guard misses, rsync would write to the "wrong" target dir).
    l_rsync_log="${SHUNIT_TMPDIR}/localtargetmount-rsync.log"
    printf '#!/bin/sh\necho "$@" >> "%s"\n' "${l_rsync_log}" > "${l_fakersync}/rsync"
    chmod +x "${l_fakersync}/rsync"

    l_sync_dst="${l_home}/cloud/SYNC"
    l_bkup_dst="${l_home}/cloud/BackUp"
    mkdir -p "${l_home}/sync" "${l_home}/sync-BP" "${l_sync_dst}" "${l_bkup_dst}"
    echo preexisting > "${l_sync_dst}/precious.txt"

    PATH="${l_fakersync}:${PATH}" "${l_checkout}/backmeup.install.sh" \
        --sync-dir="${l_home}/sync" --backup-dir="${l_home}/sync-BP" \
        --index-dir="${l_home}/sync/.locate.dir" --install-dir="${l_home}/usr/bmu" \
        --replicate-backend=local \
        --replicate-remote-sync="${l_sync_dst}" \
        --replicate-remote-backups="${l_bkup_dst}" \
        < /dev/null > "${SHUNIT_TMPDIR}/localtargetmount-install.log" 2>&1
    assertEquals "install must succeed" 0 $?

    # Simulate "target is no longer on its configured mount" by
    # rewriting the captured mountpoint to something that cannot
    # currently resolve.
    sed -i.bak \
        -e 's|^BMU_REPLICATE_REMOTE_SYNC_MOUNT=.*|BMU_REPLICATE_REMOTE_SYNC_MOUNT="/__sim_unmount_cannot_exist__"|' \
        "${l_home}/usr/bmu/bin/backmeup.setup.sh"

    # bmuDetectRsync in configure.sh above already ran "rsync --version"
    # against the fake rsync (openrsync detection, by design), so the log
    # file may already exist from that detection call. Reset it here so
    # the final assertion below cleanly measures whether replicate.sh
    # itself invoked rsync, not install-time detection.
    rm -f "${l_rsync_log}"

    PATH="${l_fakersync}:${PATH}" "${l_home}/usr/bmu/bin/backmeup.replicate.sh" \
        > "${SHUNIT_TMPDIR}/localtargetmount-run.log" 2>&1
    assertEquals "replicate must refuse when target mount no longer matches" 1 $?
    grep -q "ERROR.*SYNC.*mount\|ERROR.*target.*mount\|ERROR.*remote.*mount" "${SHUNIT_TMPDIR}/localtargetmount-run.log"
    assertTrue "error message should name the target mount mismatch" $?
    assertTrue "replica SYNC must be untouched" "[ -f '${l_sync_dst}/precious.txt' ]"
    # The fake rsync must never have been called (guard aborted first).
    assertFalse "rsync must not run when the target mount guard fires" "[ -f '${l_rsync_log}' ]"
}

testReplicateRefusesWhenBackupLacksBmumeta() {
    l_dir="${SHUNIT_TMPDIR}/bmu-replicate-nobkmeta"
    l_src_sync="${SHUNIT_TMPDIR}/bmu-replicate-nobkmeta-sync"
    l_src_bp="${SHUNIT_TMPDIR}/bmu-replicate-nobkmeta-sync-BP"
    l_remotesync="${SHUNIT_TMPDIR}/bmu-replicate-nobkmeta-remote-sync"
    l_remotebp="${SHUNIT_TMPDIR}/bmu-replicate-nobkmeta-remote-bp"
    rm -rf "${l_dir}" "${l_src_sync}" "${l_src_bp}" "${l_remotesync}" "${l_remotebp}"
    cp -R "${SB}/bin" "${l_dir}"
    # BackUp source = empty mountpoint shape (no .bmumeta). SYNC has it.
    mkdir -p "${l_src_sync}" "${l_src_bp}"
    touch "${l_src_sync}/.bmumeta"
    mkdir -p "${l_remotesync}" "${l_remotebp}"
    echo "existing" > "${l_remotebp}/precious.txt"
    sed -i.bak \
        -e "s|^BMU_DIRRSYNC=.*|BMU_DIRRSYNC=\"${l_src_sync}\"|" \
        -e "s|^BMU_DIRBACKUPS=.*|BMU_DIRBACKUPS=\"${l_src_bp}\"|" \
        "${l_dir}/backmeup.setup.sh"
    {
        echo "BMU_REPLICATE_BACKEND=\"local\""
        echo "BMU_CMDREPLICATE=\"${BMU_CMDRSYNC:-rsync} -a --delete\""
        echo "BMU_REPLICATE_REMOTE_SYNC=\"${l_remotesync}\""
        echo "BMU_REPLICATE_REMOTE_BACKUPS=\"${l_remotebp}\""
    } >> "${l_dir}/backmeup.setup.sh"

    "${l_dir}/backmeup.replicate.sh" > "${l_dir}/run.log" 2>&1
    assertEquals "must refuse to replicate from a BackUp lacking .bmumeta" 1 $?
    grep -q "ERROR.*BackUp.*bmumeta\|ERROR.*BackUp.*not mounted\|ERROR.*BackUp.*mountpoint" "${l_dir}/run.log"
    assertTrue "error message should name the missing BackUp marker" $?
    assertTrue "replica BackUp must be untouched" "[ -f '${l_remotebp}/precious.txt' ]"
}

testReplicateSyncsSyncAndHistoryToLocalStandInRemote() {
    command -v rclone > /dev/null 2>&1 || startSkipping
    l_dir="${SHUNIT_TMPDIR}/bmu-replicate-real"
    l_remotesync="${SHUNIT_TMPDIR}/bmu-replicate-real-remote-sync"
    l_remotebp="${SHUNIT_TMPDIR}/bmu-replicate-real-remote-bp"
    rm -rf "${l_dir}" "${l_remotesync}" "${l_remotebp}"
    cp -R "${SB}/bin" "${l_dir}"
    mkdir -p "${l_remotesync}" "${l_remotebp}"
    {
        echo "BMU_CMDREPLICATE=\"rclone sync\""
        echo "BMU_REPLICATE_REMOTE_SYNC=\"${l_remotesync}\""
        echo "BMU_REPLICATE_REMOTE_BACKUPS=\"${l_remotebp}\""
    } >> "${l_dir}/backmeup.setup.sh"

    "${l_dir}/backmeup.replicate.sh" > "${l_dir}/run.log" 2>&1
    assertEquals "replicate failed, see run.log" 0 $?
    grep -q "Replication complete" "${l_dir}/run.log"
    assertTrue "replicate did not announce completion" $?

    assertEquals "hello v2 with different length" \
        "`cat \"${l_remotesync}/myproject/file1.txt\" 2>/dev/null`"
    l_bkfile=`ls "${l_remotebp}/myproject"/B-*/sub/file2.txt 2>/dev/null | head -1`
    assertEquals "doomed file" "`cat \"${l_bkfile}\" 2>/dev/null`"
}

testReplicateSkipsSourceWithReplicateClassNone() {
    # Per-source replication class: a project with
    # .bmureplicate-class=none in its HISTORY dir must be excluded
    # from BOTH legs (SYNC + BackUp) of backmeup.replicate.sh.
    # Use case: a 44 GB video subtree kept in local SYNC but
    # deliberately NOT pushed off-site on every HouseKeeping run.
    command -v rclone > /dev/null 2>&1 || startSkipping
    l_dir="${SHUNIT_TMPDIR}/bmu-replicate-class"
    l_src_sync="${SHUNIT_TMPDIR}/bmu-replicate-class-sync"
    l_src_bp="${SHUNIT_TMPDIR}/bmu-replicate-class-sync-BP"
    l_remotesync="${SHUNIT_TMPDIR}/bmu-replicate-class-remote-sync"
    l_remotebp="${SHUNIT_TMPDIR}/bmu-replicate-class-remote-bp"
    rm -rf "${l_dir}" "${l_src_sync}" "${l_src_bp}" "${l_remotesync}" "${l_remotebp}"
    cp -R "${SB}/bin" "${l_dir}"
    mkdir -p "${l_remotesync}" "${l_remotebp}"
    # Two projects in SYNC + BackUp: "keepproj" (default class) and
    # "skipproj" (class=none). Both have content on both sides.
    mkdir -p "${l_src_sync}/keepproj" "${l_src_sync}/skipproj"
    mkdir -p "${l_src_bp}/keepproj/B-20261101-000000" "${l_src_bp}/skipproj/B-20261101-000000"
    echo "keep live" > "${l_src_sync}/keepproj/live.txt"
    echo "skip live" > "${l_src_sync}/skipproj/live.txt"
    echo "keep snap" > "${l_src_bp}/keepproj/B-20261101-000000/snap.txt"
    echo "skip snap" > "${l_src_bp}/skipproj/B-20261101-000000/snap.txt"
    touch "${l_src_sync}/.bmumeta" "${l_src_bp}/.bmumeta"
    # The GUI would normally write this sidecar via
    # replication::set_source_class; simulate that write directly.
    echo "none" > "${l_src_bp}/skipproj/.bmureplicate-class"

    sed -i.bak \
        -e "s|^BMU_DIRRSYNC=.*|BMU_DIRRSYNC=\"${l_src_sync}\"|" \
        -e "s|^BMU_DIRBACKUPS=.*|BMU_DIRBACKUPS=\"${l_src_bp}\"|" \
        "${l_dir}/backmeup.setup.sh"
    {
        echo "BMU_CMDREPLICATE=\"rclone sync\""
        echo "BMU_REPLICATE_REMOTE_SYNC=\"${l_remotesync}\""
        echo "BMU_REPLICATE_REMOTE_BACKUPS=\"${l_remotebp}\""
    } >> "${l_dir}/backmeup.setup.sh"

    "${l_dir}/backmeup.replicate.sh" > "${l_dir}/run.log" 2>&1
    assertEquals "replicate failed, see run.log" 0 $?
    grep -q "Skipping /skipproj/ (per-source replicate-class=none)" "${l_dir}/run.log"
    assertTrue "expected the per-source-skip announcement for skipproj" $?

    # keepproj should be on both remotes (default class).
    assertTrue "keepproj/live.txt must reach the remote SYNC" \
        "[ -f '${l_remotesync}/keepproj/live.txt' ]"
    assertTrue "keepproj/B-.../snap.txt must reach the remote BackUp" \
        "[ -f '${l_remotebp}/keepproj/B-20261101-000000/snap.txt' ]"
    # skipproj must NOT be on either remote (class=none).
    assertFalse "skipproj/live.txt must NOT reach the remote SYNC" \
        "[ -e '${l_remotesync}/skipproj' ]"
    assertFalse "skipproj/B-.../snap.txt must NOT reach the remote BackUp" \
        "[ -e '${l_remotebp}/skipproj' ]"
}

testReplicateDefaultClassIsStillReplicatedWhenSidecarSaysDefault() {
    # Explicit opposite of the test above: a sidecar with content
    # "default" must be treated the same as no sidecar at all - the
    # project replicates normally.
    command -v rclone > /dev/null 2>&1 || startSkipping
    l_dir="${SHUNIT_TMPDIR}/bmu-replicate-class-default"
    l_src_sync="${SHUNIT_TMPDIR}/bmu-replicate-class-default-sync"
    l_src_bp="${SHUNIT_TMPDIR}/bmu-replicate-class-default-sync-BP"
    l_remotesync="${SHUNIT_TMPDIR}/bmu-replicate-class-default-remote-sync"
    l_remotebp="${SHUNIT_TMPDIR}/bmu-replicate-class-default-remote-bp"
    rm -rf "${l_dir}" "${l_src_sync}" "${l_src_bp}" "${l_remotesync}" "${l_remotebp}"
    cp -R "${SB}/bin" "${l_dir}"
    mkdir -p "${l_remotesync}" "${l_remotebp}"
    mkdir -p "${l_src_sync}/proj" "${l_src_bp}/proj/B-20261101-000000"
    echo "live" > "${l_src_sync}/proj/live.txt"
    echo "snap" > "${l_src_bp}/proj/B-20261101-000000/snap.txt"
    touch "${l_src_sync}/.bmumeta" "${l_src_bp}/.bmumeta"
    echo "default" > "${l_src_bp}/proj/.bmureplicate-class"

    sed -i.bak \
        -e "s|^BMU_DIRRSYNC=.*|BMU_DIRRSYNC=\"${l_src_sync}\"|" \
        -e "s|^BMU_DIRBACKUPS=.*|BMU_DIRBACKUPS=\"${l_src_bp}\"|" \
        "${l_dir}/backmeup.setup.sh"
    {
        echo "BMU_CMDREPLICATE=\"rclone sync\""
        echo "BMU_REPLICATE_REMOTE_SYNC=\"${l_remotesync}\""
        echo "BMU_REPLICATE_REMOTE_BACKUPS=\"${l_remotebp}\""
    } >> "${l_dir}/backmeup.setup.sh"

    "${l_dir}/backmeup.replicate.sh" > "${l_dir}/run.log" 2>&1
    assertEquals "replicate failed, see run.log" 0 $?
    grep -q "Skipping /proj/" "${l_dir}/run.log"
    assertFalse "default-class project must not trigger the skip announcement" $?
    assertTrue "proj/live.txt must reach the remote SYNC with class=default" \
        "[ -f '${l_remotesync}/proj/live.txt' ]"
}

testReplicateDryRunChangesNothing() {
    command -v rclone > /dev/null 2>&1 || startSkipping
    l_dir="${SHUNIT_TMPDIR}/bmu-replicate-dry"
    l_remotesync="${SHUNIT_TMPDIR}/bmu-replicate-dry-remote-sync"
    l_remotebp="${SHUNIT_TMPDIR}/bmu-replicate-dry-remote-bp"
    rm -rf "${l_dir}" "${l_remotesync}" "${l_remotebp}"
    cp -R "${SB}/bin" "${l_dir}"
    mkdir -p "${l_remotesync}" "${l_remotebp}"
    {
        echo "BMU_CMDREPLICATE=\"rclone sync\""
        echo "BMU_REPLICATE_REMOTE_SYNC=\"${l_remotesync}\""
        echo "BMU_REPLICATE_REMOTE_BACKUPS=\"${l_remotebp}\""
    } >> "${l_dir}/backmeup.setup.sh"

    "${l_dir}/backmeup.replicate.sh" --dry-run > "${l_dir}/run.log" 2>&1
    assertEquals "dry-run replicate failed, see run.log" 0 $?
    grep -q "DRY RUN" "${l_dir}/run.log"
    assertTrue "dry-run did not announce itself" $?
    l_count=`find "${l_remotesync}" "${l_remotebp}" -type f | wc -l | tr -d ' '`
    assertEquals "dry-run copied real files to the stand-in remote" 0 "${l_count}"
}

#
# replicate (proton backend): HISTORY-only replication to Proton Drive
# via the real proton-drive CLI's command shape - exercised here
# against tests/fake-proton-drive.sh, a minimal shim (CI has no real
# Proton account to authenticate against). See that file for exactly
# which invocations it understands.
# --------------------------------------------------------------------

bmuTestProtonSetup() {
    # $1 = sandbox dir name under SHUNIT_TMPDIR - builds a fresh,
    # fully isolated bin/ + BMU_DIRBACKUPS (never the shared ${SB}
    # tree, so other tests' archive/retrieve/gitignore activity can
    # never leak into these snapshot-count assertions).
    l_bpts_dir="${SHUNIT_TMPDIR}/$1"
    rm -rf "${l_bpts_dir}"
    mkdir -p "${l_bpts_dir}/bin" "${l_bpts_dir}/sync-BP" "${l_bpts_dir}/sync/.locate.dir"
    cp -R "${BMU_BIN_SRC}/." "${l_bpts_dir}/bin"
    sed -e "s|\${HOME}/Backups/rsyncBackup-BP|${l_bpts_dir}/sync-BP|" \
        -e "s|\${HOME}/Backups/rsyncBackup|${l_bpts_dir}/sync|" \
        "${l_bpts_dir}/bin/backmeup.setup.sh.template" > "${l_bpts_dir}/bin/backmeup.setup.sh"
    {
        echo "BMU_REPLICATE_PROTON_BIN=\"${TESTS_PATH}/fake-proton-drive.sh\""
        echo "BMU_REPLICATE_PROTON_REMOTE=\"/bmug2/testhost\""
    } >> "${l_bpts_dir}/bin/backmeup.setup.sh"
}

#
# backmeup.replicate.status.sh - read-only status reporter that
# parses the status log backmeup.replicate.sh writes to
# ${BMU_DIRBACKUPS}/.bmureplicate.log. Fixture-driven: tests write
# synthetic log content shaped like real rsync --info=progress2
# output and assert the parser classifies state + extracts fields.
# ---------------------------------------------------------------------

statusSetupSandbox() {
    # $1 = unique dir name under SHUNIT_TMPDIR
    # Creates: ${SHUNIT_TMPDIR}/$1 holding a bmug2 bin checkout +
    # setup.sh pointing BackUp at ${SHUNIT_TMPDIR}/$1-bp. Returns
    # that bp dir path on stdout for the caller to populate.
    _ss_name="$1"
    _ss_dir="${SHUNIT_TMPDIR}/${_ss_name}"
    _ss_bp="${SHUNIT_TMPDIR}/${_ss_name}-bp"
    rm -rf "${_ss_dir}" "${_ss_bp}"
    mkdir -p "${_ss_dir}" "${_ss_bp}"
    cp -R "${BMU_BIN_SRC}/." "${_ss_dir}"
    sed -e "s|^BMU_DIRBACKUPS=.*|BMU_DIRBACKUPS=\"${_ss_bp}\"|" \
        "${_ss_dir}/backmeup.setup.sh.template" > "${_ss_dir}/backmeup.setup.sh"
    echo "${_ss_bp}"
}

testStatusReportsNotRunYetWhenLogMissing() {
    l_bp=$(statusSetupSandbox "stat-notrun")
    l_dir="${SHUNIT_TMPDIR}/stat-notrun"
    "${l_dir}/backmeup.replicate.status.sh" > "${l_dir}/out.log" 2>&1
    assertEquals "status with no log must exit 0" 0 $?
    grep -q "not been run" "${l_dir}/out.log"
    assertTrue "expected 'not been run' message" $?
}

testStatusReportsNotRunYetJsonWhenLogMissing() {
    l_bp=$(statusSetupSandbox "stat-notrun-json")
    l_dir="${SHUNIT_TMPDIR}/stat-notrun-json"
    "${l_dir}/backmeup.replicate.status.sh" --json > "${l_dir}/out.log" 2>&1
    assertEquals "json status with no log must exit 0" 0 $?
    grep -q '"state":"not_run_yet"' "${l_dir}/out.log"
    assertTrue "json should carry state=not_run_yet" $?
}

testStatusReportsInProgressFromRsyncProgress2Line() {
    l_bp=$(statusSetupSandbox "stat-progress")
    l_dir="${SHUNIT_TMPDIR}/stat-progress"
    # Shape of real --info=progress2 output, carriage-return-separated
    # updates on one line.
    printf 'Replicating SYNC\r         12,345,678  52%%   15.23MB/s    0:14:12\r' \
        > "${l_bp}/.bmureplicate.log"
    "${l_dir}/backmeup.replicate.status.sh" > "${l_dir}/out.log" 2>&1
    assertEquals "status with progress must exit 0" 0 $?
    grep -q "in progress" "${l_dir}/out.log"
    assertTrue "expected 'in progress' state" $?
    grep -q "15.23MB/s" "${l_dir}/out.log"
    assertTrue "expected the rate to be echoed from the latest progress line" $?
}

testStatusReportsCompleteWhenReplicationComplete() {
    l_bp=$(statusSetupSandbox "stat-complete")
    l_dir="${SHUNIT_TMPDIR}/stat-complete"
    cat > "${l_bp}/.bmureplicate.log" <<'EOF'
Replicating SYNC
Total transferred file size: 47,428,304,791 bytes
Replicating BackUp
Replication complete.
EOF
    "${l_dir}/backmeup.replicate.status.sh" > "${l_dir}/out.log" 2>&1
    assertEquals "status when complete must exit 0" 0 $?
    grep -q "state: complete" "${l_dir}/out.log"
    assertTrue "expected 'complete' state" $?
    grep -q "47,428,304,791 bytes" "${l_dir}/out.log"
    assertTrue "expected the final stats line to be echoed" $?
}

testStatusReportsErrorStateOnErrorLine() {
    l_bp=$(statusSetupSandbox "stat-error")
    l_dir="${SHUNIT_TMPDIR}/stat-error"
    cat > "${l_bp}/.bmureplicate.log" <<'EOF'
Replicating SYNC
ERROR: SYNC directory /tmp/foo is not on its configured filesystem
EOF
    "${l_dir}/backmeup.replicate.status.sh" > "${l_dir}/out.log" 2>&1
    assertEquals "status with ERROR must exit 0 (reporting only)" 0 $?
    grep -q "state: ERROR" "${l_dir}/out.log"
    assertTrue "expected ERROR state" $?
    grep -q "configured filesystem" "${l_dir}/out.log"
    assertTrue "expected the ERROR message to be echoed" $?
}

testStatusJsonSchemaStableAcrossStates() {
    # Same seven top-level keys appear regardless of state, so a
    # GUI/MCP consumer can parse unconditionally.
    l_bp=$(statusSetupSandbox "stat-json-schema")
    l_dir="${SHUNIT_TMPDIR}/stat-json-schema"
    cat > "${l_bp}/.bmureplicate.log" <<'EOF'
Replicating SYNC
Replication complete.
EOF
    "${l_dir}/backmeup.replicate.status.sh" --json > "${l_dir}/out.log" 2>&1
    assertEquals "json status must exit 0" 0 $?
    for l_field in state progress dst_size upload_queue final_stats error log; do
        grep -q "\"${l_field}\":" "${l_dir}/out.log"
        assertTrue "json schema must include '${l_field}' field" $?
    done
}

testReplicateProtonFailsCleanlyWhenNotConfigured() {
    l_dir="${SHUNIT_TMPDIR}/bmu-proton-noconfig"
    rm -rf "${l_dir}"
    cp -R "${SB}/bin" "${l_dir}"
    "${l_dir}/backmeup.replicate.proton.sh" > "${l_dir}/run.log" 2>&1
    assertEquals "must fail without replication configured" 1 $?
    grep -q "ERROR" "${l_dir}/run.log"
    assertTrue "no ERROR message shown to the user" $?
}

testReplicateProtonUploadsLiveAndArchivedThenIsIdempotent() {
    bmuTestProtonSetup "bmu-proton-first"
    l_bp="${l_bpts_dir}/sync-BP/myproj"
    mkdir -p "${l_bp}/B-20260101-000000/sub"
    echo "live content" > "${l_bp}/B-20260101-000000/file.txt"
    echo "sub content" > "${l_bp}/B-20260101-000000/sub/nested.txt"
    find "${l_bp}/B-20260101-000000" > "${l_bp}/B-20260101-000000.filelist"
    l_archstage="${SHUNIT_TMPDIR}/bmu-proton-first-archstage"
    mkdir -p "${l_archstage}/B-20251201-000000"
    echo "archived content" > "${l_archstage}/B-20251201-000000/old.txt"
    ( cd "${l_archstage}" && tar -czf "${l_bp}/B-20251201-000000.tar.gz" "B-20251201-000000" )
    find "${l_archstage}/B-20251201-000000" > "${l_bp}/B-20251201-000000.filelist"

    BMU_FAKE_PROTON_LOG="${SHUNIT_TMPDIR}/bmu-proton-first-fake.log"
    BMU_FAKE_PROTON_STATE_DIR="${SHUNIT_TMPDIR}/bmu-proton-first-fake-state"
    rm -rf "${BMU_FAKE_PROTON_LOG}" "${BMU_FAKE_PROTON_STATE_DIR}"
    : > "${BMU_FAKE_PROTON_LOG}"
    export BMU_FAKE_PROTON_LOG BMU_FAKE_PROTON_STATE_DIR

    "${l_bpts_dir}/bin/backmeup.replicate.proton.sh" > "${l_bpts_dir}/run1.log" 2>&1
    assertEquals "first replicate run failed, see run1.log" 0 $?
    grep -q "replicated myproj/B-20260101-000000" "${l_bpts_dir}/run1.log"
    assertTrue "live snapshot not reported as replicated" $?
    grep -q "replicated myproj/B-20251201-000000" "${l_bpts_dir}/run1.log"
    assertTrue "archived snapshot not reported as replicated" $?
    grep -q "^B-20260101-000000$" "${l_bp}/.bmureplicated.proton"
    assertTrue "live snapshot not recorded in state file" $?
    grep -q "^B-20251201-000000$" "${l_bp}/.bmureplicated.proton"
    assertTrue "archived snapshot not recorded in state file" $?

    l_uploadsbefore=`grep -c "filesystem upload" "${BMU_FAKE_PROTON_LOG}"`
    assertEquals "expected exactly 2 uploads on first run" 2 "${l_uploadsbefore}"

    "${l_bpts_dir}/bin/backmeup.replicate.proton.sh" > "${l_bpts_dir}/run2.log" 2>&1
    assertEquals "idempotent re-run failed, see run2.log" 0 $?
    grep -q "0 snapshot(s) replicated, 2 already done" "${l_bpts_dir}/run2.log"
    assertTrue "re-run did not report everything already done" $?
    l_uploadsafter=`grep -c "filesystem upload" "${BMU_FAKE_PROTON_LOG}"`
    assertEquals "re-run must not call upload again (state file should short-circuit it)" \
        "${l_uploadsbefore}" "${l_uploadsafter}"

    unset BMU_FAKE_PROTON_LOG BMU_FAKE_PROTON_STATE_DIR
}

testReplicateProtonFailedUploadNotMarkedThenSucceedsOnRetry() {
    bmuTestProtonSetup "bmu-proton-fail"
    l_bp="${l_bpts_dir}/sync-BP/myproj"
    mkdir -p "${l_bp}/B-20260301-000000"
    echo "will fail then succeed" > "${l_bp}/B-20260301-000000/f.txt"
    find "${l_bp}/B-20260301-000000" > "${l_bp}/B-20260301-000000.filelist"

    BMU_FAKE_PROTON_LOG="${SHUNIT_TMPDIR}/bmu-proton-fail-fake.log"
    BMU_FAKE_PROTON_STATE_DIR="${SHUNIT_TMPDIR}/bmu-proton-fail-fake-state"
    rm -rf "${BMU_FAKE_PROTON_LOG}" "${BMU_FAKE_PROTON_STATE_DIR}"
    : > "${BMU_FAKE_PROTON_LOG}"
    export BMU_FAKE_PROTON_LOG BMU_FAKE_PROTON_STATE_DIR

    BMU_FAKE_PROTON_FAIL_MATCH="20260301" "${l_bpts_dir}/bin/backmeup.replicate.proton.sh" \
        > "${l_bpts_dir}/runfail.log" 2>&1
    assertEquals "a run with a real upload failure must exit 1" 1 $?
    grep -q "ERROR.*not marked replicated" "${l_bpts_dir}/runfail.log"
    assertTrue "no ERROR reported for the failed snapshot" $?
    [ -f "${l_bp}/.bmureplicated.proton" ] && grep -qxF "B-20260301-000000" "${l_bp}/.bmureplicated.proton"
    assertFalse "failed upload was incorrectly marked replicated" $?

    "${l_bpts_dir}/bin/backmeup.replicate.proton.sh" > "${l_bpts_dir}/runretry.log" 2>&1
    assertEquals "retry without the injected failure should succeed" 0 $?
    grep -q "replicated myproj/B-20260301-000000" "${l_bpts_dir}/runretry.log"
    assertTrue "snapshot not replicated on retry" $?
    grep -qxF "B-20260301-000000" "${l_bp}/.bmureplicated.proton"
    assertTrue "snapshot not recorded in state file after successful retry" $?

    unset BMU_FAKE_PROTON_LOG BMU_FAKE_PROTON_STATE_DIR
}

testReplicateProtonDryRunChangesNothing() {
    bmuTestProtonSetup "bmu-proton-dry"
    l_bp="${l_bpts_dir}/sync-BP/myproj"
    mkdir -p "${l_bp}/B-20260101-000000"
    echo "content" > "${l_bp}/B-20260101-000000/file.txt"
    find "${l_bp}/B-20260101-000000" > "${l_bp}/B-20260101-000000.filelist"

    BMU_FAKE_PROTON_LOG="${SHUNIT_TMPDIR}/bmu-proton-dry-fake.log"
    BMU_FAKE_PROTON_STATE_DIR="${SHUNIT_TMPDIR}/bmu-proton-dry-fake-state"
    rm -rf "${BMU_FAKE_PROTON_LOG}" "${BMU_FAKE_PROTON_STATE_DIR}"
    : > "${BMU_FAKE_PROTON_LOG}"
    export BMU_FAKE_PROTON_LOG BMU_FAKE_PROTON_STATE_DIR

    "${l_bpts_dir}/bin/backmeup.replicate.proton.sh" --dry-run > "${l_bpts_dir}/rundry.log" 2>&1
    assertEquals "dry-run failed, see rundry.log" 0 $?
    grep -q "DRY RUN" "${l_bpts_dir}/rundry.log"
    assertTrue "dry-run did not announce itself" $?
    [ -f "${l_bp}/.bmureplicated.proton" ]
    assertFalse "dry-run created the state file" $?
    l_calls=`wc -l < "${BMU_FAKE_PROTON_LOG}" | tr -d ' '`
    assertEquals "dry-run must never call the proton-drive CLI at all" 0 "${l_calls}"

    unset BMU_FAKE_PROTON_LOG BMU_FAKE_PROTON_STATE_DIR
}

#
# archive facility: compress old snapshots, keep them searchable, restore
# ------------------------------------------------------------------------

testArchiveSearchAndRestore() {
    l_src="${SHUNIT_TMPDIR}/bmu/src/archproj"
    mkdir -p "${l_src}/sub"
    echo "arch v1" > "${l_src}/keep.txt"
    echo "arch bye" > "${l_src}/sub/vanish.txt"
    "${SB}/bin/backmeup.sh" "${l_src}" > /dev/null 2>&1
    sleep 1
    echo "arch v2" > "${l_src}/keep.txt"
    rm "${l_src}/sub/vanish.txt"
    "${SB}/bin/backmeup.sh" "${l_src}" > /dev/null 2>&1
    l_bk=`ls -d "${SB}/sync-BP/archproj"/B-*/ 2>/dev/null | head -1`
    l_bk="${l_bk%/}"
    assertNotNull "no snapshot created for archproj" "${l_bk}"
    l_name=`basename "${l_bk}"`

    # the days=0 cutoff is "now" at second granularity: let the clock
    # tick so the snapshot is strictly older than the cutoff
    sleep 1

    # dry-run: reports but changes nothing
    "${SB}/bin/backmeup.archive.sh" -n archproj 0 > "${SB}/arch-dry.log" 2>&1
    assertEquals "archive dry-run failed" 0 $?
    grep -q "would archive ${l_name}" "${SB}/arch-dry.log"
    assertTrue "dry-run did not report the archivable snapshot" $?
    assertTrue "dry-run removed the snapshot dir" "[ -d '${l_bk}' ]"
    [ -f "${l_bk}.tar.gz" ]
    assertFalse "dry-run created a tarball" $?

    # real archive, days=0 so every existing snapshot is "old"
    "${SB}/bin/backmeup.archive.sh" archproj 0 > "${SB}/arch.log" 2>&1
    assertEquals "archive failed, see arch.log" 0 $?
    assertTrue "tarball missing after archive" "[ -f '${l_bk}.tar.gz' ]"
    [ -d "${l_bk}" ]
    assertFalse "snapshot dir still on disk after archive" $?
    assertTrue "searchable filelist was lost" "[ -f '${l_bk}.filelist' ]"
    tar -tzf "${l_bk}.tar.gz" | grep -q "sub/vanish.txt"
    assertTrue "archived tar misses the deleted file" $?

    # archived snapshots stay searchable via plain grep of the filelist,
    # marked as archived - works even with no locate installed
    "${SB}/bin/backmeup.locate.sh" vanish 2>/dev/null \
        | grep -q "archproj/${l_name}/sub/vanish.txt (archived)"
    assertTrue "archived file not found by backmeup.locate.sh" $?

    # restore brings back the exact content and removes the tarball
    "${SB}/bin/backmeup.unarchive.sh" archproj "${l_name}" > "${SB}/unarch.log" 2>&1
    assertEquals "unarchive failed, see unarch.log" 0 $?
    assertEquals "arch bye" "`cat \"${l_bk}/sub/vanish.txt\" 2>/dev/null`"
    [ -f "${l_bk}.tar.gz" ]
    assertFalse "tarball still present after restore" $?
}

testArchiveKeepsFreshSnapshots() {
    # with the default age (no days argument) nothing here is old enough
    "${SB}/bin/backmeup.archive.sh" archproj > "${SB}/arch-fresh.log" 2>&1
    assertEquals "archive with default age failed" 0 $?
    grep -q "No snapshots older than" "${SB}/arch-fresh.log"
    assertTrue "fresh snapshots were considered for archiving" $?
    l_count=`ls "${SB}/sync-BP/archproj"/B-*.tar.gz 2>/dev/null | wc -l`
    assertEquals "a fresh snapshot was archived" 0 `expr ${l_count}`
}

testArchiveRejectsNonNumericDays() {
    "${SB}/bin/backmeup.archive.sh" archproj notanumber > "${SB}/arch-bad.log" 2>&1
    assertEquals "must reject a non-numeric days argument" 1 $?
    grep -q "ERROR" "${SB}/arch-bad.log"
    assertTrue "no ERROR message for a non-numeric days argument" $?
}

testArchiveMissingProjectFails() {
    "${SB}/bin/backmeup.archive.sh" doesnotexistproj \
        > "${SB}/arch-noproj.log" 2>&1
    assertEquals "must fail archiving a project with no history" 1 $?
    grep -q "no history for" "${SB}/arch-noproj.log"
    assertTrue "no explanation for the missing-history project" $?
}

testArchiveCreatesMissingFilelist() {
    # a snapshot created without going through backmeup.sh (or one whose
    # filelist was lost) must still get a filelist before being archived
    l_bp="${SB}/sync-BP/barefilelistproj"
    mkdir -p "${l_bp}/B-20200101-000000/sub"
    echo "bare" > "${l_bp}/B-20200101-000000/sub/f.txt"
    assertFalse "unexpected pre-existing filelist" \
        "[ -f '${l_bp}/B-20200101-000000.filelist' ]"

    "${SB}/bin/backmeup.archive.sh" barefilelistproj 0 \
        > "${SB}/arch-nofilelist.log" 2>&1
    assertEquals "archive failed, see arch-nofilelist.log" 0 $?
    assertTrue "archive did not create the missing filelist" \
        "[ -f '${l_bp}/B-20200101-000000.filelist' ]"
    grep -q "sub/f.txt" "${l_bp}/B-20200101-000000.filelist"
    assertTrue "created filelist does not mention the snapshot's content" $?
}

testArchiveLeavesSnapshotOnTarFailure() {
    l_bp="${SB}/sync-BP/tarfailproj"
    mkdir -p "${l_bp}/B-20200101-000000"
    echo "precious" > "${l_bp}/B-20200101-000000/keep.txt"

    l_dir="${SHUNIT_TMPDIR}/bmu-tarfail"
    rm -rf "${l_dir}"
    cp -R "${SB}/bin" "${l_dir}"
    l_faketar="${SHUNIT_TMPDIR}/faketar-archive"
    mkdir -p "${l_faketar}"
    printf '#!/bin/sh\nexit 1\n' > "${l_faketar}/tar"
    chmod +x "${l_faketar}/tar"

    PATH="${l_faketar}:${PATH}" "${l_dir}/backmeup.archive.sh" \
        tarfailproj 0 > "${l_dir}/run.log" 2>&1
    assertEquals "must fail when tar fails" 1 $?
    grep -q "ERROR: tar failed" "${l_dir}/run.log"
    assertTrue "no ERROR message when tar fails" $?
    assertTrue "snapshot directory removed despite tar failing" \
        "[ -d '${l_bp}/B-20200101-000000' ]"
    [ -f "${l_bp}/B-20200101-000000.tar.gz" ]
    assertFalse "a tarball was kept despite tar failing" $?
    [ -f "${l_bp}/B-20200101-000000.tar.gz.part" ]
    assertFalse "a partial tarball was left behind" $?
}

#
# unarchive edge cases
# ---------------------

testUnarchiveMissingArchiveFails() {
    mkdir -p "${SB}/sync-BP/nosucharchiveproj"
    "${SB}/bin/backmeup.unarchive.sh" nosucharchiveproj B-20200101-000000 \
        > "${SB}/unarch-missing.log" 2>&1
    assertEquals "must fail restoring a nonexistent archive" 1 $?
    grep -q "no archive found" "${SB}/unarch-missing.log"
    assertTrue "no explanation for the missing archive" $?
}

testUnarchiveRefusesExistingDir() {
    l_bp="${SB}/sync-BP/unarchclashproj"
    mkdir -p "${l_bp}/B-20200101-000000"
    echo "already here" > "${l_bp}/B-20200101-000000/x.txt"
    # a tarball happens to exist too (e.g. a stale leftover from a prior,
    # incomplete restore) - the directory clash must still win
    ( cd "${l_bp}" && tar -czf B-20200101-000000.tar.gz B-20200101-000000 )

    "${SB}/bin/backmeup.unarchive.sh" unarchclashproj B-20200101-000000 \
        > "${SB}/unarch-clash.log" 2>&1
    assertEquals "must refuse to overwrite an existing snapshot dir" 1 $?
    grep -q "already exists as a directory" "${SB}/unarch-clash.log"
    assertTrue "no explanation for the directory clash" $?
    assertEquals "already here" "`cat \"${l_bp}/B-20200101-000000/x.txt\" 2>/dev/null`"
    assertTrue "archive removed despite refusing to restore" \
        "[ -f '${l_bp}/B-20200101-000000.tar.gz' ]"
}

testArchiveMediaKindSkipsGzipAndNamesPlainTar() {
    # Per-source kind=media: ${BMU_DIRBACKUPS}/<project>/.bmukind
    # with content "media" switches archive.sh from `tar -czf
    # <name>.tar.gz` to `tar -cf <name>.tar`. Verify: resulting
    # file is a plain tar not a gzipped tar, filename ends in .tar
    # (not .tar.gz), and the entries are intact so unarchive works.
    l_src="${SHUNIT_TMPDIR}/bmu/src/mediaproj"
    mkdir -p "${l_src}"
    echo "media v1" > "${l_src}/photo.jpg"
    "${SB}/bin/backmeup.sh" "${l_src}" > /dev/null 2>&1
    sleep 1
    echo "media v2" > "${l_src}/photo.jpg"
    "${SB}/bin/backmeup.sh" "${l_src}" > /dev/null 2>&1
    l_bk=`ls -d "${SB}/sync-BP/mediaproj"/B-*/ 2>/dev/null | head -1`
    l_bk="${l_bk%/}"
    assertNotNull "test setup: no snapshot for mediaproj" "${l_bk}"
    l_name=`basename "${l_bk}"`
    echo "media" > "${SB}/sync-BP/mediaproj/.bmukind"
    sleep 1

    "${SB}/bin/backmeup.archive.sh" mediaproj 0 > "${SB}/archive-media.log" 2>&1
    assertEquals "archive on media-kind source must succeed" 0 $?
    assertTrue "media-kind archive must land as .tar" \
        "[ -f '${SB}/sync-BP/mediaproj/${l_name}.tar' ]"
    assertFalse "media-kind archive must NOT be gzipped" \
        "[ -f '${SB}/sync-BP/mediaproj/${l_name}.tar.gz' ]"
    # file(1) sanity: plain .tar must not report gzip magic.
    file "${SB}/sync-BP/mediaproj/${l_name}.tar" 2>/dev/null | grep -qi "gzip"
    assertFalse "media .tar must not be gzip-compressed" $?
    # Unarchive round-trip: should transparently handle the .tar.
    "${SB}/bin/backmeup.unarchive.sh" mediaproj "${l_name}" \
        > "${SB}/unarchive-media.log" 2>&1
    assertEquals "unarchive of media .tar must succeed" 0 $?
    assertTrue "media snapshot dir restored by unarchive" "[ -d '${l_bk}' ]"
    assertFalse "the .tar must be removed after successful unarchive" \
        "[ -f '${SB}/sync-BP/mediaproj/${l_name}.tar' ]"
}

testArchiveGenericKindStillProducesTarGz() {
    # Explicit opposite: an explicit "generic" sidecar (and the
    # no-sidecar case too) must behave as today - .tar.gz with
    # gzip. Zero-regression contract.
    l_src="${SHUNIT_TMPDIR}/bmu/src/genericproj"
    mkdir -p "${l_src}"
    echo "generic v1" > "${l_src}/doc.txt"
    "${SB}/bin/backmeup.sh" "${l_src}" > /dev/null 2>&1
    sleep 1
    echo "generic v2" > "${l_src}/doc.txt"
    "${SB}/bin/backmeup.sh" "${l_src}" > /dev/null 2>&1
    l_bk=`ls -d "${SB}/sync-BP/genericproj"/B-*/ 2>/dev/null | head -1`
    l_bk="${l_bk%/}"
    assertNotNull "test setup: no snapshot for genericproj" "${l_bk}"
    l_name=`basename "${l_bk}"`
    echo "generic" > "${SB}/sync-BP/genericproj/.bmukind"
    sleep 1

    "${SB}/bin/backmeup.archive.sh" genericproj 0 > "${SB}/archive-generic.log" 2>&1
    assertEquals "archive on generic-kind source must succeed" 0 $?
    assertTrue "generic-kind archive must land as .tar.gz" \
        "[ -f '${SB}/sync-BP/genericproj/${l_name}.tar.gz' ]"
    assertFalse "generic-kind archive must NOT produce a plain .tar" \
        "[ -f '${SB}/sync-BP/genericproj/${l_name}.tar' ]"
}

testArchiveRefusesWhenLockHeld() {
    # A concurrent backmeup.sh and backmeup.archive.sh on the same
    # project race on the same B-<stamp> dir: archive would tar a
    # snapshot while the backup is still writing into it. Take the
    # same per-project lock backmeup.sh already does.
    l_src="${SHUNIT_TMPDIR}/bmu/src/archlockproj"
    mkdir -p "${l_src}"
    echo "lock me v1" > "${l_src}/file.txt"
    "${SB}/bin/backmeup.sh" "${l_src}" > /dev/null 2>&1
    sleep 1
    echo "lock me v2" > "${l_src}/file.txt"
    "${SB}/bin/backmeup.sh" "${l_src}" > /dev/null 2>&1
    l_bk=`ls -d "${SB}/sync-BP/archlockproj"/B-*/ 2>/dev/null | head -1`
    l_bk="${l_bk%/}"
    assertNotNull "test setup: no snapshot created for archlockproj" "${l_bk}"
    l_name=`basename "${l_bk}"`
    sleep 1

    . "${SB}/bin/backmeup.shellfunctions.sh"
    l_lockdir="${SB}/sync-BP/archlockproj/.bmulock"
    bmuAcquireLock "${l_lockdir}"
    assertTrue "test setup: failed to acquire the simulated lock" $?

    "${SB}/bin/backmeup.archive.sh" archlockproj 0 \
        > "${SB}/archlock.log" 2>&1
    assertEquals "archive should refuse while the project lock is held" 1 $?
    grep -q "already in progress\|lock" "${SB}/archlock.log"
    assertTrue "expected a lock-held error message" $?
    assertFalse "no tarball must be created while locked" \
        "[ -f '${l_bk}.tar.gz' ]"
    assertFalse "no .part tarball must linger while locked" \
        "[ -f '${l_bk}.tar.gz.part' ]"
    assertTrue "snapshot dir must still be on disk" "[ -d '${l_bk}' ]"

    bmuReleaseLock "${l_lockdir}"
    "${SB}/bin/backmeup.archive.sh" archlockproj 0 \
        > "${SB}/archlock-ok.log" 2>&1
    assertEquals "archive should succeed once the lock is released" 0 $?
    assertTrue "tarball should exist after the lock-free archive" \
        "[ -f '${l_bk}.tar.gz' ]"
    assertFalse "lock dir should be released after a successful archive" \
        "[ -d '${l_lockdir}' ]"
}

testUnarchiveRefusesWhenLockHeld() {
    l_bp="${SB}/sync-BP/unarchlockproj"
    mkdir -p "${l_bp}/B-20200101-000000"
    echo "inside" > "${l_bp}/B-20200101-000000/x.txt"
    ( cd "${l_bp}" && tar -czf B-20200101-000000.tar.gz B-20200101-000000 \
        && rm -rf B-20200101-000000 )
    assertTrue "test setup: tarball not created" \
        "[ -f '${l_bp}/B-20200101-000000.tar.gz' ]"

    . "${SB}/bin/backmeup.shellfunctions.sh"
    l_lockdir="${l_bp}/.bmulock"
    bmuAcquireLock "${l_lockdir}"
    assertTrue "test setup: failed to acquire the simulated lock" $?

    "${SB}/bin/backmeup.unarchive.sh" unarchlockproj B-20200101-000000 \
        > "${SB}/unarchlock.log" 2>&1
    assertEquals "unarchive should refuse while the project lock is held" 1 $?
    grep -q "already in progress\|lock" "${SB}/unarchlock.log"
    assertTrue "expected a lock-held error message" $?
    assertFalse "snapshot dir must not have been extracted while locked" \
        "[ -d '${l_bp}/B-20200101-000000' ]"
    assertTrue "archive must still exist after a refused unarchive" \
        "[ -f '${l_bp}/B-20200101-000000.tar.gz' ]"

    bmuReleaseLock "${l_lockdir}"
    "${SB}/bin/backmeup.unarchive.sh" unarchlockproj B-20200101-000000 \
        > "${SB}/unarchlock-ok.log" 2>&1
    assertEquals "unarchive should succeed once the lock is released" 0 $?
    assertTrue "extracted snapshot must appear" \
        "[ -f '${l_bp}/B-20200101-000000/x.txt' ]"
    assertFalse "lock dir should be released after a successful unarchive" \
        "[ -d '${l_lockdir}' ]"
}

testUnarchiveLeavesArchiveOnExtractFailure() {
    l_bp="${SB}/sync-BP/unarchfailproj"
    mkdir -p "${l_bp}"
    touch "${l_bp}/B-20200101-000000.tar.gz"

    l_dir="${SHUNIT_TMPDIR}/bmu-unarchfail"
    rm -rf "${l_dir}"
    cp -R "${SB}/bin" "${l_dir}"
    l_faketar="${SHUNIT_TMPDIR}/faketar-unarchive"
    mkdir -p "${l_faketar}"
    printf '#!/bin/sh\nexit 1\n' > "${l_faketar}/tar"
    chmod +x "${l_faketar}/tar"

    PATH="${l_faketar}:${PATH}" "${l_dir}/backmeup.unarchive.sh" \
        unarchfailproj B-20200101-000000 > "${l_dir}/run.log" 2>&1
    assertEquals "must fail when extraction fails" 1 $?
    grep -q "ERROR: extraction failed" "${l_dir}/run.log"
    assertTrue "no ERROR message when extraction fails" $?
    assertTrue "archive removed despite extraction failing" \
        "[ -f '${l_bp}/B-20200101-000000.tar.gz' ]"
    [ -d "${l_bp}/B-20200101-000000" ]
    assertFalse "a snapshot directory appeared despite extraction failing" $?
}

#
# backmeup.retrieve.sh - safe extraction, not restoration: pulls a
# file (or a whole snapshot) out of history to a chosen destination,
# live or archived, without ever touching SYNC or modifying HISTORY.
# ---------------------------------------------------------------------
testRetrieveSingleFileFromLiveSnapshot() {
    l_src="${SHUNIT_TMPDIR}/bmu/src/retrieveliveproj"
    mkdir -p "${l_src}/sub"
    echo "keep v1" > "${l_src}/keep.txt"
    echo "will vanish" > "${l_src}/sub/vanish.txt"
    "${SB}/bin/backmeup.sh" "${l_src}" > /dev/null 2>&1
    sleep 1
    echo "keep v2" > "${l_src}/keep.txt"
    rm "${l_src}/sub/vanish.txt"
    "${SB}/bin/backmeup.sh" "${l_src}" > /dev/null 2>&1

    l_snap=`ls -d "${SB}/sync-BP/retrieveliveproj"/B-*/ | head -1`
    l_snap=`basename "${l_snap%/}"`
    l_dest="${SHUNIT_TMPDIR}/retrieve-live-dest"

    "${SB}/bin/backmeup.retrieve.sh" retrieveliveproj "${l_snap}" \
        sub/vanish.txt "${l_dest}" > "${SHUNIT_TMPDIR}/retrieve-live.log" 2>&1
    assertEquals "retrieve from a live snapshot failed" 0 $?
    assertEquals "will vanish" "`cat \"${l_dest}/vanish.txt\" 2>/dev/null`"
    assertFalse "retrieve modified the real snapshot dir" \
        "[ ! -f '${SB}/sync-BP/retrieveliveproj/${l_snap}/sub/vanish.txt' ]"
}

testRetrieveSingleFileFromArchivedSnapshot() {
    l_src="${SHUNIT_TMPDIR}/bmu/src/retrievearchproj"
    mkdir -p "${l_src}/sub"
    echo "keep v1" > "${l_src}/keep.txt"
    echo "archived content" > "${l_src}/sub/vanish.txt"
    "${SB}/bin/backmeup.sh" "${l_src}" > /dev/null 2>&1
    sleep 1
    echo "keep v2" > "${l_src}/keep.txt"
    rm "${l_src}/sub/vanish.txt"
    "${SB}/bin/backmeup.sh" "${l_src}" > /dev/null 2>&1

    l_snap=`ls -d "${SB}/sync-BP/retrievearchproj"/B-*/ | head -1`
    l_snap=`basename "${l_snap%/}"`
    sleep 1
    "${SB}/bin/backmeup.archive.sh" retrievearchproj 0 > /dev/null 2>&1
    l_tgz="${SB}/sync-BP/retrievearchproj/${l_snap}.tar.gz"
    assertTrue "setup: snapshot was not actually archived" "[ -f '${l_tgz}' ]"
    l_tgz_before=`cat "${l_tgz}" | wc -c`

    l_dest="${SHUNIT_TMPDIR}/retrieve-arch-dest"
    "${SB}/bin/backmeup.retrieve.sh" retrievearchproj "${l_snap}" \
        sub/vanish.txt "${l_dest}" > "${SHUNIT_TMPDIR}/retrieve-arch.log" 2>&1
    assertEquals "retrieve from an archived snapshot failed, see retrieve-arch.log" \
        0 $?
    assertEquals "archived content" "`cat \"${l_dest}/vanish.txt\" 2>/dev/null`"

    l_tgz_after=`cat "${l_tgz}" | wc -c`
    assertEquals "the .tar.gz changed size - retrieve must be read-only against it" \
        "${l_tgz_before}" "${l_tgz_after}"
    assertFalse "retrieve left a live snapshot dir behind in HISTORY" \
        "[ -d '${SB}/sync-BP/retrievearchproj/${l_snap}' ]"
}

testRetrieveWholeSnapshotFromLive() {
    l_src="${SHUNIT_TMPDIR}/bmu/src/retrievewholeliveproj"
    mkdir -p "${l_src}"
    echo "a" > "${l_src}/a.txt"
    echo "b" > "${l_src}/b.txt"
    "${SB}/bin/backmeup.sh" "${l_src}" > /dev/null 2>&1
    sleep 1
    echo "a2" > "${l_src}/a.txt"
    "${SB}/bin/backmeup.sh" "${l_src}" > /dev/null 2>&1

    l_snap=`ls -d "${SB}/sync-BP/retrievewholeliveproj"/B-*/ | head -1`
    l_snap=`basename "${l_snap%/}"`
    l_dest="${SHUNIT_TMPDIR}/retrieve-whole-live-dest"

    "${SB}/bin/backmeup.retrieve.sh" retrievewholeliveproj "${l_snap}" "${l_dest}" \
        > "${SHUNIT_TMPDIR}/retrieve-whole-live.log" 2>&1
    assertEquals "whole-snapshot retrieve from a live snapshot failed" 0 $?
    assertTrue "retrieved snapshot missing its own file" \
        "[ -f '${l_dest}/${l_snap}/a.txt' ]"
}

testRetrieveWholeSnapshotFromArchived() {
    l_src="${SHUNIT_TMPDIR}/bmu/src/retrievewholearchproj"
    mkdir -p "${l_src}"
    echo "a" > "${l_src}/a.txt"
    echo "b" > "${l_src}/b.txt"
    "${SB}/bin/backmeup.sh" "${l_src}" > /dev/null 2>&1
    sleep 1
    echo "a2" > "${l_src}/a.txt"
    "${SB}/bin/backmeup.sh" "${l_src}" > /dev/null 2>&1

    l_snap=`ls -d "${SB}/sync-BP/retrievewholearchproj"/B-*/ | head -1`
    l_snap=`basename "${l_snap%/}"`
    sleep 1
    "${SB}/bin/backmeup.archive.sh" retrievewholearchproj 0 > /dev/null 2>&1

    l_dest="${SHUNIT_TMPDIR}/retrieve-whole-arch-dest"
    "${SB}/bin/backmeup.retrieve.sh" retrievewholearchproj "${l_snap}" "${l_dest}" \
        > "${SHUNIT_TMPDIR}/retrieve-whole-arch.log" 2>&1
    assertEquals "whole-snapshot retrieve from an archived snapshot failed" 0 $?
    assertTrue "retrieved snapshot missing its own file" \
        "[ -f '${l_dest}/${l_snap}/a.txt' ]"
}

testRetrieveFailsWhenSnapshotMissing() {
    "${SB}/bin/backmeup.retrieve.sh" retrievewholeliveproj B-19990101-000000 \
        "${SHUNIT_TMPDIR}/retrieve-missing-dest" \
        > "${SHUNIT_TMPDIR}/retrieve-missing.log" 2>&1
    assertEquals "must fail cleanly when the snapshot doesn't exist" 1 $?
    grep -q "no snapshot found" "${SHUNIT_TMPDIR}/retrieve-missing.log"
    assertTrue "no clear explanation for the missing snapshot" $?
}

testRetrieveRefusesToOverwriteExistingDestination() {
    l_snap=`ls -d "${SB}/sync-BP/retrieveliveproj"/B-*/ | head -1`
    l_snap=`basename "${l_snap%/}"`
    l_dest="${SHUNIT_TMPDIR}/retrieve-clash-dest"
    mkdir -p "${l_dest}"
    echo "already here" > "${l_dest}/keep.txt"

    "${SB}/bin/backmeup.retrieve.sh" retrieveliveproj "${l_snap}" keep.txt "${l_dest}" \
        > "${SHUNIT_TMPDIR}/retrieve-clash.log" 2>&1
    assertEquals "must refuse rather than silently overwrite the destination" \
        1 $?
    grep -q "already exists" "${SHUNIT_TMPDIR}/retrieve-clash.log"
    assertTrue "no explanation for the destination clash" $?
    assertEquals "already here" "`cat \"${l_dest}/keep.txt\" 2>/dev/null`"
}

testRetrieveRejectsPathTraversal() {
    l_snap=`ls -d "${SB}/sync-BP/retrieveliveproj"/B-*/ | head -1`
    l_snap=`basename "${l_snap%/}"`

    "${SB}/bin/backmeup.retrieve.sh" retrieveliveproj "${l_snap}" \
        ../../../etc/passwd "${SHUNIT_TMPDIR}/retrieve-traversal-dest" \
        > "${SHUNIT_TMPDIR}/retrieve-traversal.log" 2>&1
    assertEquals "must reject a path-traversal relative-path" 1 $?
    grep -q "must not contain" "${SHUNIT_TMPDIR}/retrieve-traversal.log"
    assertTrue "no explanation for the rejected path" $?
    assertFalse "a destination directory was created despite the rejection" \
        "[ -d '${SHUNIT_TMPDIR}/retrieve-traversal-dest' ]"
}

testRetrieveDryRunChangesNothing() {
    l_snap=`ls -d "${SB}/sync-BP/retrieveliveproj"/B-*/ | head -1`
    l_snap=`basename "${l_snap%/}"`
    l_dest="${SHUNIT_TMPDIR}/retrieve-dryrun-dest"

    "${SB}/bin/backmeup.retrieve.sh" -n retrieveliveproj "${l_snap}" \
        keep.txt "${l_dest}" > "${SHUNIT_TMPDIR}/retrieve-dryrun.log" 2>&1
    assertEquals "dry-run must still exit 0" 0 $?
    grep -q "would retrieve" "${SHUNIT_TMPDIR}/retrieve-dryrun.log"
    assertTrue "dry-run did not report what it would do" $?
    assertFalse "dry-run created the destination directory" \
        "[ -d '${l_dest}' ]"
}

#
# .gitignore / .bmuignore support
# --------------------------------
testGitignoreExcludedByDefault() {
    l_src="${SB}/src/giproj"
    mkdir -p "${l_src}/sub"
    echo "keep" > "${l_src}/keep.txt"
    echo "secret" > "${l_src}/secret.log"
    echo "*.log" > "${l_src}/.gitignore"
    echo "nested-secret" > "${l_src}/sub/debug.tmp"
    echo "*.tmp" > "${l_src}/sub/.gitignore"
    "${SB}/bin/backmeup.sh" "${l_src}" > "${SB}/gi.log" 2>&1
    assertEquals "backup with a .gitignore must still succeed" 0 $?
    assertTrue "keep.txt missing from the mirror" \
        "[ -f '${SB}/sync/giproj/keep.txt' ]"
    assertTrue ".gitignore itself should still be backed up, same as a real checkout" \
        "[ -f '${SB}/sync/giproj/.gitignore' ]"
    [ -e "${SB}/sync/giproj/secret.log" ]
    assertFalse "top-level .gitignore pattern was not honored" $?
    [ -e "${SB}/sync/giproj/sub/debug.tmp" ]
    assertFalse "nested .gitignore pattern was not honored" $?
}

testGitDirExcludedButGithubDirKeptWhenGitignoreRespected() {
    # Real gap, found by the user: .gitignore itself never needs to
    # mention .git (git doesn't need telling to ignore its own
    # metadata - it's implicit), so respecting .gitignore alone never
    # excluded it - every project's full git history got mirrored for
    # no benefit, since the project is already versioned by git
    # itself. Excluded unconditionally whenever gitignore-respecting
    # is on, rather than something each project's own .bmuignore has
    # to spell out. .github (CI config) is a different, longer name
    # and must never be caught by this - it's real project content.
    l_src="${SB}/src/gitdirproj"
    mkdir -p "${l_src}/.git" "${l_src}/.github/workflows"
    echo "keep" > "${l_src}/keep.txt"
    echo "git internals" > "${l_src}/.git/HEAD"
    echo "ci config" > "${l_src}/.github/workflows/ci.yml"
    "${SB}/bin/backmeup.sh" "${l_src}" > "${SB}/gitdir.log" 2>&1
    assertEquals "backup must still succeed" 0 $?
    assertTrue "keep.txt missing from the mirror" \
        "[ -f '${SB}/sync/gitdirproj/keep.txt' ]"
    assertFalse ".git must not be mirrored while respecting .gitignore" \
        "[ -e '${SB}/sync/gitdirproj/.git' ]"
    assertTrue ".github must still be backed up - it is not .git" \
        "[ -f '${SB}/sync/gitdirproj/.github/workflows/ci.yml' ]"
}

testGitDirStillBackedUpWhenGitignoreDisabled() {
    l_src="${SB}/src/gitdiroffproj"
    mkdir -p "${l_src}/.git"
    echo "keep" > "${l_src}/keep.txt"
    "${SB}/bin/backmeup.sh" "${l_src}" > /dev/null 2>&1

    echo 'BMU_GITIGNORE="no"' > "${SB}/sync-BP/gitdiroffproj/.bmuconfig"
    echo "git internals" > "${l_src}/.git/HEAD"
    sleep 1
    "${SB}/bin/backmeup.sh" "${l_src}" > "${SB}/gitdiroff.log" 2>&1
    assertEquals 0 $?
    assertTrue ".git exclusion is tied to gitignore-respecting - BMU_GITIGNORE=no must back it up too" \
        "[ -f '${SB}/sync/gitdiroffproj/.git/HEAD' ]"
}

testBmuignoreNotConsultedByDefault() {
    l_src="${SB}/src/bmuiproj"
    mkdir -p "${l_src}"
    echo "content" > "${l_src}/extra.dat"
    echo "extra.dat" > "${l_src}/.bmuignore"
    "${SB}/bin/backmeup.sh" "${l_src}" > "${SB}/bmui.log" 2>&1
    assertEquals 0 $?
    assertTrue ".bmuignore must be inert until explicitly activated per project" \
        "[ -f '${SB}/sync/bmuiproj/extra.dat' ]"
}

testBmuignoreConsultedWhenEnabled() {
    l_src="${SB}/src/bmuionproj"
    mkdir -p "${l_src}"
    echo "content" > "${l_src}/extra.dat"
    echo "extra.dat" > "${l_src}/.bmuignore"
    "${SB}/bin/backmeup.sh" "${l_src}" > /dev/null 2>&1

    echo 'BMU_BMUIGNORE="yes"' > "${SB}/sync-BP/bmuionproj/.bmuconfig"
    sleep 1
    echo "content2" > "${l_src}/other.txt"
    "${SB}/bin/backmeup.sh" "${l_src}" > "${SB}/bmuion.log" 2>&1
    assertEquals 0 $?
    assertTrue "other.txt missing from the mirror" \
        "[ -f '${SB}/sync/bmuionproj/other.txt' ]"
    [ -e "${SB}/sync/bmuionproj/extra.dat" ]
    assertFalse ".bmuignore not honored once BMU_BMUIGNORE=yes" $?
}

testGitignoreCanBeDisabledPerProject() {
    l_src="${SB}/src/gioffproj"
    mkdir -p "${l_src}"
    echo "keep" > "${l_src}/keep.txt"
    "${SB}/bin/backmeup.sh" "${l_src}" > /dev/null 2>&1

    echo 'BMU_GITIGNORE="no"' > "${SB}/sync-BP/gioffproj/.bmuconfig"
    echo "secret" > "${l_src}/secret.log"
    echo "*.log" > "${l_src}/.gitignore"
    sleep 1
    "${SB}/bin/backmeup.sh" "${l_src}" > "${SB}/gioff.log" 2>&1
    assertEquals 0 $?
    assertTrue "secret.log should be backed up once BMU_GITIGNORE=no" \
        "[ -f '${SB}/sync/gioffproj/secret.log' ]"
}

testNewlyIgnoredFileMovesToHistory() {
    # A file that was already backed up and then gets newly excluded is
    # not the same as it never existing: --delete removes it from the
    # live mirror, but --backup (already unconditionally active) must
    # still catch it into a B-<date> snapshot, exactly like any other
    # deletion - verified for real against rsync 3.5.0 before relying
    # on it here.
    l_src="${SB}/src/gimoveproj"
    mkdir -p "${l_src}"
    echo "will be ignored later" > "${l_src}/later.log"
    "${SB}/bin/backmeup.sh" "${l_src}" > /dev/null 2>&1
    assertTrue "later.log missing after the first (pre-gitignore) run" \
        "[ -f '${SB}/sync/gimoveproj/later.log' ]"

    echo "*.log" > "${l_src}/.gitignore"
    sleep 1
    "${SB}/bin/backmeup.sh" "${l_src}" > "${SB}/gimove.log" 2>&1
    assertEquals 0 $?
    [ -e "${SB}/sync/gimoveproj/later.log" ]
    assertFalse "later.log still in the live mirror after being gitignored" $?

    l_bdir=`ls -d "${SB}/sync-BP/gimoveproj"/B-*/ 2>/dev/null | head -1`
    l_bdir=${l_bdir%/}
    assertNotNull "no snapshot created when later.log was newly ignored" "${l_bdir}"
    assertEquals "will be ignored later" \
        "`cat \"${l_bdir}/later.log\" 2>/dev/null`"
}

testGuiVersionStaysInSyncWithBmuVersion() {
    # The GUI ships as its own app bundle (macOS .dmg, Linux .deb/
    # AppImage) with its own version metadata in three separate files -
    # nothing ties them to BMU_VERSION by default, so a shell-only
    # version bump silently leaves the app bundle reporting a stale
    # version forever (it shipped at 0.1.0 through every 2.x release
    # until this test existed). Fail loudly instead.
    l_bmu_version=`grep '^BMU_VERSION="' "${BMU_BIN_SRC}/backmeup.configure.sh" \
        | sed -e 's/^BMU_VERSION="//' -e 's/"$//'`
    assertNotNull "could not read BMU_VERSION from backmeup.configure.sh" "${l_bmu_version}"

    l_gui_dir="${TESTS_PATH}/../gui"

    l_pkg_version=`python3 -c \
        "import json; print(json.load(open('${l_gui_dir}/package.json'))['version'])"`
    assertEquals "gui/package.json version out of sync with BMU_VERSION" \
        "${l_bmu_version}" "${l_pkg_version}"

    l_tauri_version=`python3 -c \
        "import json; print(json.load(open('${l_gui_dir}/src-tauri/tauri.conf.json'))['version'])"`
    assertEquals "gui/src-tauri/tauri.conf.json version out of sync with BMU_VERSION" \
        "${l_bmu_version}" "${l_tauri_version}"

    l_cargo_version=`grep '^version = "' "${l_gui_dir}/src-tauri/Cargo.toml" | head -1 \
        | sed -e 's/^version = "//' -e 's/"$//'`
    assertEquals "gui/src-tauri/Cargo.toml version out of sync with BMU_VERSION" \
        "${l_bmu_version}" "${l_cargo_version}"
}

#
# photo-exit Phase 1 shell wrappers (bin/backmeup.photo-*.sh) - hermetic:
# tests never invoke the real bmug2-exif-scan binary. A one-line fake
# shell script stands in via BMUG2_EXIF_SCAN_BIN, emitting controlled
# NDJSON so the wrappers' resolution + the awk aggregator can be exercised
# independently of the Rust crate's build state.
# ------------------------------------------------------------------

photo_mktmp() {
    # mktemp -d, cross-platform: GNU takes --suffix, BSD/macOS doesn't.
    mktemp -d 2>/dev/null || mktemp -d -t 'bmu-photo'
}

photo_write_fake_bin() {
    # $1: dest path, $2: here-doc body (NDJSON that the fake binary emits,
    # one record per line, verbatim; $1 (the photo directory arg) is
    # ignored by the fake - these tests don't care about real file walking).
    cat > "$1" <<EOF
#!/bin/sh
cat <<NDJSON
$2
NDJSON
EOF
    chmod +x "$1"
}

testPhotoScanNoArgsShowsUsage() {
    out=`"${BMU_BIN_SRC}/backmeup.photo-scan.sh" 2>&1`
    rc=$?
    assertEquals "photo-scan.sh must exit 2 with no args" 2 ${rc}
    echo "${out}" | grep -q "usage:" || fail "photo-scan.sh must print usage to stderr with no args"
}

testPhotoScanHelpFlagExitsZero() {
    out=`"${BMU_BIN_SRC}/backmeup.photo-scan.sh" --help 2>&1`
    rc=$?
    assertEquals "photo-scan.sh --help must exit 0" 0 ${rc}
    echo "${out}" | grep -q "usage:" || fail "photo-scan.sh --help must print usage"
}

testPhotoScanMissingBinaryErrors() {
    # Isolate every resolution path: copy the script into a clean tempdir
    # so that the sibling-binary and dev-checkout-release-target fallbacks
    # ("${script_dir}/bmug2-exif-scan" and
    #  "${script_dir}/../exif-scan/target/release/bmug2-exif-scan") can't
    # find anything, then shrink PATH so a PATH-lookup can't either, and
    # clear BMUG2_EXIF_SCAN_BIN. Only then is "not found" the real outcome.
    tdir=`photo_mktmp`
    cp "${BMU_BIN_SRC}/backmeup.photo-scan.sh" "${tdir}/photo-scan.sh"
    out=`BMUG2_EXIF_SCAN_BIN= PATH=/usr/bin "${tdir}/photo-scan.sh" /tmp 2>&1`
    rc=$?
    assertEquals "photo-scan.sh must exit 1 when it can't find the binary" 1 ${rc}
    echo "${out}" | grep -q "bmug2-exif-scan not found" \
        || fail "photo-scan.sh must name the missing binary in its error"
    rm -rf "${tdir}"
}

testPhotoScanResolvesViaEnvVar() {
    tdir=`photo_mktmp`
    fake="${tdir}/fake-bmug2-exif-scan"
    photo_write_fake_bin "${fake}" '{"path":"/a.jpg","size_bytes":1,"format":"JPEG","parse_status":"ok"}'
    out=`BMUG2_EXIF_SCAN_BIN="${fake}" "${BMU_BIN_SRC}/backmeup.photo-scan.sh" /ignored 2>&1`
    rc=$?
    assertEquals "photo-scan.sh must exit 0 when the binary resolves via env" 0 ${rc}
    echo "${out}" | grep -q '"path":"/a.jpg"' \
        || fail "photo-scan.sh must pass through the binary's stdout verbatim"
    rm -rf "${tdir}"
}

testPhotoReportAggregatesFormatsAndParseStatus() {
    tdir=`photo_mktmp`
    fake="${tdir}/fake-bmug2-exif-scan"
    body='{"path":"/a.jpg","size_bytes":100,"format":"JPEG","class":"original","exif":{"camera_make":"Apple","date_taken":"2024:03:15 10:00:00","gps_present":true},"parse_status":"ok","takeout_sidecar_present":false}
{"path":"/b.heic","size_bytes":200,"format":"HEIC","class":"original","exif":{"camera_make":"Apple","date_taken":"2024:01:01 08:00:00","gps_present":false},"parse_status":"ok","takeout_sidecar_present":true}
{"path":"/c.jpg","size_bytes":50,"format":"JPEG","class":"derivative","parse_status":"no_exif","takeout_sidecar_present":true}
{"path":"/d.png","size_bytes":10,"format":"PNG","class":"unknown","parse_status":"parse_error","takeout_sidecar_present":false}
{"path":"/e.png","size_bytes":5,"format":"PNG","class":"screenshot","parse_status":"no_exif","takeout_sidecar_present":false}'
    photo_write_fake_bin "${fake}" "${body}"
    out=`BMUG2_EXIF_SCAN_BIN="${fake}" "${BMU_BIN_SRC}/backmeup.photo-report.sh" /ignored`
    rc=$?
    assertEquals "photo-report.sh must exit 0" 0 ${rc}
    echo "${out}" | grep -q '"total_count":5' || fail "total_count: ${out}"
    echo "${out}" | grep -q '"total_bytes":365' || fail "total_bytes: ${out}"
    echo "${out}" | grep -q '"ok":2' || fail "by_parse_status.ok: ${out}"
    echo "${out}" | grep -q '"no_exif":2' || fail "by_parse_status.no_exif: ${out}"
    echo "${out}" | grep -q '"parse_error":1' || fail "by_parse_status.parse_error: ${out}"
    echo "${out}" | grep -q '"JPEG":2' || fail "by_format.JPEG: ${out}"
    echo "${out}" | grep -q '"HEIC":1' || fail "by_format.HEIC: ${out}"
    echo "${out}" | grep -q '"PNG":2' || fail "by_format.PNG: ${out}"
    echo "${out}" | grep -q '"Apple":2' || fail "cameras.Apple: ${out}"
    echo "${out}" | grep -q '"gps_count":1' || fail "gps_count: ${out}"
    echo "${out}" | grep -q '"takeout_sidecar_count":2' || fail "takeout_sidecar_count: ${out}"
    echo "${out}" | grep -q '"original":2' || fail "by_class.original: ${out}"
    echo "${out}" | grep -q '"derivative":1' || fail "by_class.derivative: ${out}"
    echo "${out}" | grep -q '"screenshot":1' || fail "by_class.screenshot: ${out}"
    echo "${out}" | grep -q '"unknown":1' || fail "by_class.unknown: ${out}"
    echo "${out}" | grep -q '"earliest":"2024:01:01 08:00:00"' || fail "date_range.earliest: ${out}"
    echo "${out}" | grep -q '"latest":"2024:03:15 10:00:00"' || fail "date_range.latest: ${out}"
    echo "${out}" | grep -q '"with_date":2' || fail "date_range.with_date: ${out}"
    echo "${out}" | grep -q '"without_date":3' || fail "date_range.without_date: ${out}"
    echo "${out}" | grep -q '"/d.png"' || fail "parse_errors list missing /d.png: ${out}"
    rm -rf "${tdir}"
}

testPhotoReportEmptyScanEmitsZerosAndNullDate() {
    tdir=`photo_mktmp`
    fake="${tdir}/fake-bmug2-exif-scan"
    photo_write_fake_bin "${fake}" ""
    out=`BMUG2_EXIF_SCAN_BIN="${fake}" "${BMU_BIN_SRC}/backmeup.photo-report.sh" /ignored`
    assertEquals "empty scan must still report a valid JSON envelope" 0 $?
    echo "${out}" | grep -q '"total_count":0' || fail "total_count must be 0: ${out}"
    echo "${out}" | grep -q '"date_range":null' || fail "date_range must be null when nothing dated: ${out}"
    echo "${out}" | grep -q '"parse_errors":\[\]' || fail "parse_errors must be an empty array: ${out}"
    rm -rf "${tdir}"
}

testPhotoReportNoArgsShowsUsage() {
    out=`"${BMU_BIN_SRC}/backmeup.photo-report.sh" 2>&1`
    rc=$?
    assertEquals "photo-report.sh must exit 2 with no args" 2 ${rc}
    echo "${out}" | grep -q "usage:" || fail "photo-report.sh must print usage to stderr"
}

#
# load shunit2
# ------------
. "${TESTS_PATH}/shunit2"
