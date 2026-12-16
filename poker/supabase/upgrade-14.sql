-- Update 14 (POKER project). Safe to run again.
-- The first game is now called "Joker Luck" (in the history of chips moved).
do $$
declare src text; f text;
begin
  foreach f in array array['public.load_chips(text,numeric)', 'public.cash_out(text)'] loop
    src := pg_get_functiondef(f::regprocedure);
    src := replace(src, '''Wild Deuce''', '''Joker Luck''');
    execute src;
  end loop;
end $$;
