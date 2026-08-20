use 5.00503;
use strict;
use warnings;
use lib "t/lib";
use SQLiteTest qw/connect_ok/;
use Test::More;
use DBD::SQLite;

# The sqlite_multicore attribute lets blocking sqlite3 calls release the perl
# interpreter (via perlmulticore) so that, under Coro::Multicore, other Coro
# threads keep running while a query executes in a separate thread.
BEGIN {
    unless ( eval { require Coro; require Coro::AnyEvent; require Coro::Multicore; 1 } ) {
        plan skip_all => "Coro::Multicore (and Coro) required for this test";
    }
    # import at compile time so async's prototype (&@) is in scope below
    Coro->import;
    Coro::AnyEvent->import;
    Coro::Multicore->import; # enables multicore (its import calls enable 1)
}

use Time::HiRes qw/time/;


# --- attribute get/set -----------------------------------------------------
{
    my $dbh = connect_ok();
    is $dbh->{sqlite_multicore}, 0, "sqlite_multicore defaults to off";
    $dbh->{sqlite_multicore} = 1;
    is $dbh->{sqlite_multicore}, 1, "sqlite_multicore can be turned on";
    $dbh->{sqlite_multicore} = 0;
    is $dbh->{sqlite_multicore}, 0, "sqlite_multicore can be turned off";
    $dbh->disconnect;
}

{
    my $dbh = connect_ok( sqlite_multicore => 1 );
    is $dbh->{sqlite_multicore}, 1, "sqlite_multicore honoured at connect";
    $dbh->disconnect;
}

# --- functional correctness with the interpreter released ------------------
my $HEAVY = "WITH RECURSIVE c(x) AS "
          . "(SELECT 1 UNION ALL SELECT x+1 FROM c WHERE x < 4000000) "
          . "SELECT count(*) FROM c";

sub heavy {
    my ($mc) = @_;
    my $dbh = DBI->connect( "dbi:SQLite:dbname=:memory:", "", "",
                            { RaiseError => 1, sqlite_multicore => $mc } );
    my ($n) = $dbh->selectrow_array($HEAVY);
    $dbh->disconnect;
    return $n;
}

# run two heavy queries concurrently, each with its own handle
sub two {
    my ($mc) = @_;
    my @r;
    my $t  = time;
    my @co = map { my $i = $_; async { $r[$i] = heavy($mc) } } 0, 1;
    $_->join for @co;
    return ( time - $t, @r );
}

heavy(1); # warm up

my $t0 = time; my $single = heavy(1); my $one = time - $t0;
is $single, 4000000, "correct result with sqlite_multicore on";

my ( $off, @roff ) = two(0);
my ( $on,  @ron )  = two(1);
is_deeply [ @roff ], [ 4000000, 4000000 ], "concurrent (off) results correct";
is_deeply [ @ron  ], [ 4000000, 4000000 ], "concurrent (on) results correct";

# Concurrency is timing-dependent; report it, and only assert it when the
# machine clearly shows parallelism (a clean ~2x serial baseline when off).
diag sprintf "single=%.3fs  2xoff=%.3fs (%.2fx)  2xon=%.3fs (%.2fx)",
    $one, $off, $off / $one, $on, $on / $one;

SKIP: {
    skip "no clean serial baseline (machine loaded or single core?)", 1
        unless $off > 1.7 * $one;
    ok $on < 0.7 * $off,
        sprintf "sqlite_multicore overlaps concurrent queries (off=%.2fx on=%.2fx of single)",
        $off / $one, $on / $one;
}

done_testing;
