# P0: decode the v4 ATAN parameter (234-bit) into its 13 18-bit entries
v = 0xa0005000290014400a300518028c0145c0a2c0511027ed12e408000
print([(v >> (18 * i)) & 0x3FFFF for i in range(13)])
