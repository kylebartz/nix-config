{
  # Disable version checking
  programs.reaper.settings = {
    reaper.verchk = 0;
    SWS."BR - StartupVersionCheck" = "0 0 0000000000";
  };
}
