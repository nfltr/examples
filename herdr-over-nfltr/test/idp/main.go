// Command idp is the test's OpenID Connect provider for topology 7: the
// approver at the customer is a person, and a person joins an organisation
// by signing in at an IdP (nfltr people invite --sign-in URL). It is the
// relay SDK's test IdP (github.com/nfltr/relay/client/appenrol/idptest) as
// a process: it signs in the one person its argument names at once, prints
// its URL (loopback) on the first line of standard output and serves until
// it is killed.
package main

import (
	"fmt"
	"os"
	"os/signal"
	"syscall"

	"github.com/nfltr/relay/client/appenrol/idptest"
)

func main() {
	if len(os.Args) != 2 {
		fmt.Fprintln(os.Stderr, "usage: idp <email>")
		os.Exit(2)
	}
	p := idptest.New(os.Args[1])
	defer p.Close()
	fmt.Println(p.URL)
	sig := make(chan os.Signal, 1)
	signal.Notify(sig, syscall.SIGINT, syscall.SIGTERM)
	<-sig
}
