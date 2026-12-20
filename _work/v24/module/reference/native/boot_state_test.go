package main

import "testing"

func TestBootstrapTracksInactiveFrequencyState(t *testing.T) {
 active := BootPolicy{Min: []string{"300000", "400000", "400000"}, Max: []string{"1600000", "1400000", "1550000"}}
 inactive := BootPolicy{Min: []string{"300000", "300000", "300000"}, Max: []string{"1200000", "1000000", "1100000"}}
 cfg := BootConfig{Modes: map[string]BootPolicy{"powersave:app":active,"powersave:inactive":inactive,"balance:app":active}}
 for _, tt := range []struct{mode,state,want string}{
  {"powersave:app","powersave:inactive","1200000"},
  {"powersave:app","powersave:active","1600000"},
  {"powersave:app","","1600000"},
  {"balance:app","powersave:inactive","1600000"},
 } {
  got,ok:=bootPolicyForState(cfg,tt.mode,tt.state)
  if !ok || got.Max[0]!=tt.want {t.Fatalf("%s/%s got %+v",tt.mode,tt.state,got)}
 }
 delete(cfg.Modes,"powersave:inactive")
 got,ok:=bootPolicyForState(cfg,"powersave:app","powersave:inactive")
 if !ok || got.Max[0]!="1600000" {t.Fatal("legacy config fallback lost")}
 if _,ok:=bootPolicyForState(cfg,"unknown:app","");ok {t.Fatal("unknown policy accepted")}
}
