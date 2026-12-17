// SPDX-License-Identifier: GPL-2.0
/* tc ingress: decapsulate IPv4 in UDP to port PORT (FOU), set the destination
 * MAC to B1_MAC and redirect the inner packet to the egress of B0_IFINDEX.
 * decap.sh defines PORT, B0_IFINDEX and B1_MAC when it builds the object.
 */
#include <linux/bpf.h>
#include <linux/if_ether.h>
#include <linux/in.h>
#include <linux/ip.h>
#include <linux/udp.h>
#include <linux/pkt_cls.h>

static long (*bpf_skb_store_bytes)(void *skb, __u32 off, const void *from,
				   __u32 len, __u64 flags) = (void *)BPF_FUNC_skb_store_bytes;
static long (*bpf_skb_adjust_room)(void *skb, __s32 len_diff, __u32 mode,
				   __u64 flags) = (void *)BPF_FUNC_skb_adjust_room;
static long (*bpf_redirect)(__u32 ifindex, __u64 flags) = (void *)BPF_FUNC_redirect;

__attribute__((section("tc"), used))
int decap(struct __sk_buff *skb)
{
	void *data = (void *)(long)skb->data, *end = (void *)(long)skb->data_end;
	struct ethhdr *eth = data;
	struct iphdr *ip = (void *)(eth + 1);
	struct udphdr *udp = (void *)(ip + 1);
	const __u8 mac[ETH_ALEN] = { B1_MAC };

	if ((void *)(udp + 1) > end || eth->h_proto != __builtin_bswap16(ETH_P_IP) ||
	    ip->ihl != 5 || ip->protocol != IPPROTO_UDP ||
	    udp->dest != __builtin_bswap16(PORT))
		return TC_ACT_OK;
	if (bpf_skb_adjust_room(skb, -(__s32)(sizeof(*ip) + sizeof(*udp)), BPF_ADJ_ROOM_MAC,
				BPF_F_ADJ_ROOM_DECAP_L3_IPV4 | BPF_F_ADJ_ROOM_DECAP_L4_UDP) ||
	    bpf_skb_store_bytes(skb, 0, mac, ETH_ALEN, 0))
		return TC_ACT_SHOT;
	return bpf_redirect(B0_IFINDEX, 0);
}

char _license[] __attribute__((section("license"), used)) = "GPL";
