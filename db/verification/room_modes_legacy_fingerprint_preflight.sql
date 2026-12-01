-- READ ONLY: exact deployed Role02 bodies observed 2026-12-01.
-- Must all match before Room Modes rollout; do not repair drift automatically.
begin transaction read only;
with expected(signature,digest) as (values
 ('assign_series_game(uuid,bigint,uuid,text,jsonb)','afc15d4b37095d3a5a903b50c74dedfe'),
 ('close_open_room(uuid)','5caffdceaf37c7a60da9755100e0be57'),
 ('create_open_room()','79a8a35fecaf6ee8b9167db66bcee412'),
 ('create_series_room(text,integer,text,text,text)','bcb577a4b33a2d7b67ae5f28b2b22c97'),
 ('end_open_room_round(uuid)','c2249cd2d958e0635b6735bd0dff7e72'),
 ('host_add_player_to_room(uuid,text)','a60a5f417007d5b17e74bd161898bb55'),
 ('host_kick_room_member(uuid,uuid)','f36a740a5468214126ae1d382b5694f5'),
 ('host_requeue_room_member(uuid,uuid)','d7f34f879bb52e30f0bbe4e6714e5b57'),
 ('prepare_next_open_room_round(uuid)','5c3bc3993a45cac926f93cda662ad7c4'),
 ('replace_open_room_player(uuid,bigint,uuid)','b761c062f7aac6ed99071da242e4f032'),
 ('report_series_result(uuid,bigint,uuid,text,text,boolean,boolean)','e8cb4ec995c1f52dfb7a44cb42c0fb85'),
 ('save_open_room_lineup(uuid,bigint,jsonb)','6b229eef0b729de337fa0a16dd6516e5'),
 ('set_room_allocation_mode(uuid,bigint,text)','ca835721a186b391d7ba8bb0ea37d4ae'),
 ('set_room_play_style(uuid,bigint,text)','d4f79e54de2f1e00b5e36738660550ac'),
 ('start_open_room_round(uuid)','285aff033ee0c59c1f260df8186702c9'),
 ('start_series_game(uuid,bigint)','84b632e8325f0695d4655e36b2904a8f'),
 ('swap_open_room_players(uuid,bigint,uuid,uuid)','98e51268765b66690201c89a0ab6c22e')
)
select e.signature,e.digest expected_md5,p.oid,md5(p.prosrc) actual_md5,
 coalesce(md5(p.prosrc)=e.digest,false) fingerprint_matches
from expected e left join pg_proc p on p.oid=to_regprocedure('public.'||e.signature)
order by e.signature;
rollback;
