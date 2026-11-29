{
  source = {
    owner = "nestybox";
    repo = "sysbox";
    tag = "v0.7.2";
    hash = "sha256-p55T//z9S7VJvnT3sgYKk9WsY91+lQxPt9N0D50Hw5I=";
    fetchSubmodules = true;
  };

  # Gitlinks recorded by sysbox@cb77e18 (v0.7.2); the components have no v0.7.2 tags.
  components = {
    sysbox-runc = {
      rev = "583e8008fcf5018a40201c28505a500292fe2c83";
      vendorHash = "sha256-ZtjpmZHCxvAgrzNYH4YK+Z3XPgCpcoNV+L66UjWb4cM=";
    };
    sysbox-mgr = {
      rev = "a14866548fcbb62aba5052e73c81e7c1b9bfc8b2";
      vendorHash = "sha256-HuTPna2InuzAFD+Kkc/vynqwa9AtPbJ3uYqScUjtpYM=";
    };
    sysbox-fs = {
      rev = "201ec1380ba5af0c8a677b718c7c3805af2b280c";
      vendorHash = "sha256-0Ot1lzmSC7eRauUKRmDjuScJNunW7SpoVYBxXrymczU=";
    };
  };
}
