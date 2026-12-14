// Command server runs the SSD Catalog sync server: PocketBase (admin UI,
// backups) plus the catalog API the Mac app talks to.
package main

import (
	"log"
	"os"

	"github.com/pocketbase/pocketbase"

	"ssdcatalog/server/catalog"
)

func main() {
	app := pocketbase.New()

	teamKey := os.Getenv("TEAM_KEY")
	if teamKey == "" {
		log.Println("warning: TEAM_KEY is not set; new Macs cannot register until it is")
	}

	catalog.Register(app, catalog.Config{TeamKey: teamKey})

	if err := app.Start(); err != nil {
		log.Fatal(err)
	}
}
