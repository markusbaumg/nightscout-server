# Used by bin/pull, runs on the server: the value of every variable that
# looks secret or personal (CUSTOM_TITLE is often a name) becomes a ${NAME}
# placeholder, so it never leaves the server. AUTH_DEFAULT_ROLES gets the
# template default. Handles `- KEY=value`, `- "KEY=value"` and `KEY: value`.
s#^([[:space:]]*-[[:space:]]*)(["'])(AUTH_DEFAULT_ROLES)=.*$#\1\2\3=${AUTH_DEFAULT_ROLES:-denied}\2#
s#^([[:space:]]*-?[[:space:]]*)(AUTH_DEFAULT_ROLES)([=:][[:space:]]*).*$#\1\2\3${AUTH_DEFAULT_ROLES:-denied}#
s#^([[:space:]]*-[[:space:]]*)(["'])([A-Z0-9_]*(SECRET|PASS|TOKEN|KEY|USER|URI|URL|CONNECTION|LOGIN|ACCOUNT|MAIL|PHONE|TITLE|NAME|HOST)[A-Z0-9_]*)=.*$#\1\2\3=${\3}\2#
s#^([[:space:]]*-?[[:space:]]*)([A-Z0-9_]*(SECRET|PASS|TOKEN|KEY|USER|URI|URL|CONNECTION|LOGIN|ACCOUNT|MAIL|PHONE|TITLE|NAME|HOST)[A-Z0-9_]*)([=:][[:space:]]*).*$#\1\2\4${\2}#
# Lower-case environment items (Nightscout also reads lower-case names).
s#^([[:space:]]*-[[:space:]]*["']?)([a-z0-9_]*(secret|pass|token|key|user|uri|url|connection|login|account|mail|phone|title|name|host)[a-z0-9_]*)=[^"']*#\1\2=${\2}#
