package main

import (
	"reflect"
	"testing"
)

func TestPrefixedCommand(t *testing.T) {
	// no prefix -> engine runs directly, no wrapper args.
	if name, args := prefixedCommand(nil, "/bin/sf"); name != "/bin/sf" || args != nil {
		t.Errorf("no prefix: got (%q, %v), want (/bin/sf, nil)", name, args)
	}

	// single-element prefix (supernice) -> engine becomes the sole arg.
	name, args := prefixedCommand([]string{"/Users/matt/bin/supernice"}, "/bin/sf")
	if name != "/Users/matt/bin/supernice" || !reflect.DeepEqual(args, []string{"/bin/sf"}) {
		t.Errorf("supernice prefix: got (%q, %v)", name, args)
	}

	// multi-element prefix -> preserved in order with the engine last.
	name, args = prefixedCommand([]string{"taskpolicy", "-d", "throttle", "nice", "-n20"}, "/bin/lc0")
	if name != "taskpolicy" || !reflect.DeepEqual(args, []string{"-d", "throttle", "nice", "-n20", "/bin/lc0"}) {
		t.Errorf("taskpolicy prefix: got (%q, %v)", name, args)
	}
}
